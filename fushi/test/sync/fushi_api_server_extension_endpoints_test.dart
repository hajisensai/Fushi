// BUG-530：浏览器扩展（Netflix 等）查词/制卡端点必须在 FushiApiServer 上可用——扩展被
// 安装助手自动配置指向该 server（port 19633 + fushiApiKey），用 `Basic base64('hibiki:'+key)`
// 鉴权，POST `/api/lookup/dictionary` + `/api/mine`。历史 bug：这两个端点当时只在
// FushiSyncServer 实现 → Netflix 查词/制卡全断。本测在真实 HTTP 层复现扩展请求验证修复。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import 'package:fushi_engine/sync/forwarded_mine_payload.dart';
import 'package:fushi_engine/sync/fushi_remote_api_handlers.dart'
    show RemoteThemeColorsProvider;
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/remote_existing_card.dart';
import 'package:fushi_engine/sync/remote_mine_preview.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';
import 'package:fushi/src/media/favorites/web_video_favorite.dart';
import 'package:fushi/src/media/video/browser_video_study_bridge.dart';
import 'package:fushi/src/lookup/lookup_word_audio_entries.dart';
import 'package:fushi/src/sync/fushi_api_server.dart';
import 'package:fushi/src/sync/extension_profile_api.dart';
import 'package:fushi/src/models/popup_header_buttons.dart';
import 'package:fushi/src/sync/yomitan_tokenize_adapter.dart';
import 'package:fushi_anki/fushi_anki.dart';

import '../helpers/memory_pref_store.dart';

class _FakeLookup implements FushiRemoteLookupService {
  String? lastTerm;
  int fullLookupCount = 0;
  int popupLookupCount = 0;
  RemoteAudioLookup? audioResult;

  /// 最近一次 lookupAudio 收到的整个请求（null = 没被调用）。
  WordAudioRequest? lastAudio;

  /// true = 查不到任何词条（两条查词路径都回 null）。
  bool noMatch = false;
  @override
  Future<LookupOutcome> lookup(LookupQuery query) async => query.popupOnly
      ? LookupOutcome(
          popup: await searchDictionaryPopup(
            term: query.rawTerm,
            wildcards: query.wildcards,
            maximumTerms: query.maxTerms,
          ),
        )
      : LookupOutcome.ofResult(
          await searchDictionary(
            term: query.rawTerm,
            wildcards: query.wildcards,
            maximumTerms: query.maxTerms,
          ),
        );

  Future<DictionarySearchResult?> searchDictionary({
    required String term,
    required bool wildcards,
    required int maximumTerms,
  }) async {
    fullLookupCount++;
    lastTerm = term;
    if (noMatch) return null;
    return DictionarySearchResult(
      searchTerm: term,
      entries: <DictionaryEntry>[DictionaryEntry(word: term, meaning: 'm')],
    );
  }

  Future<RemoteDictionaryPopupLookup?> searchDictionaryPopup({
    required String term,
    required bool wildcards,
    required int maximumTerms,
  }) async {
    popupLookupCount++;
    lastTerm = term;
    if (noMatch) return null;
    return RemoteDictionaryPopupLookup(
      popupJson: '{"html":"<b>$term</b>"}',
      bestLength: 0,
    );
  }

  @override
  Future<RemoteAudioLookup?> lookupAudio(WordAudioRequest request) async {
    lastAudio = request;
    return audioResult;
  }
}

class _FakeMining implements FushiRemoteMiningService, ExtensionMiningButtons {
  @override
  PopupHeaderButtonsConfig headerButtons = PopupHeaderButtonsConfig.defaults;
  MiningRequestOverrides? duplicateOverrides;
  @override
  Future<bool> isDuplicateForButton(
    String expression,
    String reading,
    MiningRequestOverrides overrides,
  ) async {
    duplicateOverrides = overrides;
    return isDuplicate(expression: expression, reading: reading);
  }

  Map<String, String>? plainFields;
  ImmersionMinePayload? immersionPayload;

  /// 纯文本制卡的结局（默认新卡落成）。
  String plainResult = 'success';
  @override
  Future<RemoteMineResult> mineEntry({
    required Map<String, String> fields,
    required String sentence,
    AnkiMiningContext? context,
  }) async {
    plainFields = fields;
    return RemoteMineResult(result: plainResult);
  }

  @override
  Future<RemoteMineResult> mineImmersion(ImmersionMinePayload payload) async {
    immersionPayload = payload;
    return const RemoteMineResult(result: 'success');
  }

  ForwardedMinePayload? forwardedPayload;

  @override
  Future<RemoteMineResult> mineForwarded(ForwardedMinePayload payload) async {
    forwardedPayload = payload;
    return const RemoteMineResult(result: 'success');
  }

  bool dupResult = false;
  String? lastDupExpression;
  String? lastDupReading;
  @override
  Future<bool> isDuplicate({
    required String expression,
    required String reading,
  }) async {
    lastDupExpression = expression;
    lastDupReading = reading;
    return dupResult;
  }

  // Issue #1409：弹窗 ↗「在 Anki 中打开」（/api/anki/open）的捕获。
  AnkiOpenWordOutcome openResult = AnkiOpenWordOutcome.opened;
  String? lastOpenExpression;
  String? lastOpenReading;
  @override
  Future<AnkiOpenWordOutcome> openWordInAnki({
    required String expression,
    required String reading,
  }) async {
    lastOpenExpression = expression;
    lastOpenReading = reading;
    return openResult;
  }

  // 互联 Lapis 客制化端点的捕获（/api/anki/note-type/*）。
  AnkiNoteTypeDefinition? noteTypeDef;
  String? lastNoteTypeRead;
  (String, String)? lastStylingWrite;

  @override
  Future<AnkiNoteTypeDefinition?> readNoteTypeDefinition(
    String modelName,
  ) async {
    lastNoteTypeRead = modelName;
    return noteTypeDef;
  }

  @override
  Future<bool> updateNoteTypeStyling(String modelName, String css) async {
    lastStylingWrite = (modelName, css);
    return true;
  }

  @override
  Future<bool> updateNoteTypeTemplates(
    String modelName,
    List<AnkiCardTemplate> templates,
  ) async => true;

  @override
  Future<bool> probeMediaMaintenance() async => false;

  @override
  Future<AnkiMediaDedupReport?> runMediaDedup({bool dryRun = true}) async =>
      null;
}

/// 能管理已有卡片的主机（反馈 NRFGJuBBVY）。
class _FakeCardMining extends _FakeMining
    implements FushiRemoteExistingCardService, FushiRemoteMinePreviewService {
  @override
  Future<List<MinedFieldPreview>?> previewMine(
    ImmersionMinePayload payload,
  ) async => <MinedFieldPreview>[
    MinedFieldPreview(
      name: 'Word',
      value: '${payload.fields['expression']}|${payload.sentence}',
      generatedAtMining: false,
      suggested: true,
    ),
  ];

  final List<(AnkiNoteHandle, ImmersionMinePayload)> overwrites =
      <(AnkiNoteHandle, ImmersionMinePayload)>[];
  AnkiNoteHandle? opened;

  @override
  Future<bool> canManageExistingCards() async => true;

  @override
  Future<List<RemoteExistingCard>> findExistingCards({
    required String expression,
    required String reading,
    MiningRequestOverrides? overrides,
  }) async => <RemoteExistingCard>[
    RemoteExistingCard(
      const MinedNoteRef(
        note: AnkiNoteHandle(collection: 'c', noteId: 7),
        preview: '猫',
      ),
      canUndoOverwrite: overwrites.isNotEmpty,
    ),
  ];

  @override
  Future<bool> openExistingCard(AnkiNoteHandle note) async {
    opened = note;
    return true;
  }

  @override
  Future<RemoteMineResult> overwriteExistingCard(
    AnkiNoteHandle note,
    ImmersionMinePayload payload,
  ) async {
    overwrites.add((note, payload));
    return const RemoteMineResult(result: 'success');
  }

  @override
  bool canUndoOverwrite(AnkiNoteHandle note) => overwrites.isNotEmpty;

  @override
  Future<RemoteOverwriteUndo> undoOverwrite(AnkiNoteHandle note) async {
    overwrites.clear();
    return const RemoteOverwriteUndo(ok: true, message: '已恢复');
  }
}

String _basic(String token) =>
    'Basic ${base64Encode(utf8.encode('hibiki:$token'))}';

Future<HttpClientResponse> _post(
  int port,
  String path,
  Map<String, dynamic> body, {
  String? auth,
}) async {
  // 不在这里 close client（响应尚未被调用方读取）；测试进程退出即回收。
  final HttpClient c = HttpClient();
  final HttpClientRequest req = await c.postUrl(
    Uri.parse('http://127.0.0.1:$port$path'),
  );
  req.headers.contentType = ContentType.json;
  if (auth != null) req.headers.set('authorization', auth);
  req.write(jsonEncode(body));
  return req.close();
}

Future<Map<String, dynamic>> _json(HttpClientResponse resp) async {
  final String s = await resp.transform(utf8.decoder).join();
  return jsonDecode(s) as Map<String, dynamic>;
}

Future<HttpClientResponse> _get(String url) async {
  final HttpClient c = HttpClient();
  final HttpClientRequest req = await c.getUrl(Uri.parse(url));
  return req.close();
}

Future<List<int>> _collectBytes(HttpClientResponse resp) async {
  final List<int> out = <int>[];
  await for (final List<int> chunk in resp) {
    out.addAll(chunk);
  }
  return out;
}

void main() {
  const Tokenizer tok = _noopTokenize;

  group('FushiApiServer browser-extension endpoints (BUG-530)', () {
    late _FakeLookup lookup;
    late _FakeMining mining;
    late FushiApiServer server;

    Future<void> startServer({
      String? apiKey,
      RemoteThemeColorsProvider? themeColorsProvider,
      LookupWordAudioEntries Function()? audioSourcesProvider,
      String? Function()? extensionBuildProvider,
      String Function()? appLocaleProvider,
      void Function(double maxWidth, double maxHeight)? onExtensionPopupSize,
      void Function(BrowserVideoSample sample)? onExtensionStudy,
      BrowserVideoStudyActivitySink? onExtensionStudyActivity,
      ExtensionFavoriteHandler? onExtensionFavorite,
      ExtensionVideoFavoriteHandler? onExtensionVideoFavorite,
      bool withMining = true,
      bool withCards = false,
    }) async {
      lookup = _FakeLookup();
      mining = withCards ? _FakeCardMining() : _FakeMining();
      server = FushiApiServer(
        port: 0, // ephemeral
        lookupService: lookup,
        miningService: withMining ? mining : null,
        tokenizer: tok,
        themeColorsProvider: themeColorsProvider,
        audioSourcesProvider: audioSourcesProvider,
        extensionBuildProvider: extensionBuildProvider,
        appLocaleProvider: appLocaleProvider,
        onExtensionPopupSize: onExtensionPopupSize,
        onExtensionStudy: onExtensionStudy,
        onExtensionStudyActivity: onExtensionStudyActivity,
        onExtensionFavorite: onExtensionFavorite,
        onExtensionVideoFavorite: onExtensionVideoFavorite,
        apiKey: apiKey,
      );
      await server.start();
    }

    tearDown(() async => server.stop());

    test('已有卡片端点：列出 → 覆写 → 撤销，覆写不走新建', () async {
      await startServer(apiKey: 'k123', withCards: true);
      final _FakeCardMining cards = mining as _FakeCardMining;
      Future<Map<String, dynamic>> post(
        String path,
        Map<String, dynamic> body,
      ) async {
        final HttpClientResponse resp = await _post(
          server.port,
          path,
          body,
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 200, reason: path);
        return _json(resp);
      }

      const Map<String, dynamic> note = <String, dynamic>{
        'noteId': 7,
        'noteCollection': 'c',
      };
      const Map<String, dynamic> word = <String, dynamic>{'expression': '猫'};
      mining.dupResult = true;
      expect((await post('/api/duplicate', word))['manageable'], isTrue);
      expect(
        ((await post('/api/anki/matches', word))['matches'] as List<dynamic>)
            .single,
        <String, dynamic>{...note, 'preview': '猫'},
      );
      expect((await post('/api/anki/note/open', note))['opened'], isTrue);
      expect(cards.opened?.noteId, 7);

      final Map<String, dynamic> out = await post(
        '/api/anki/overwrite',
        <String, dynamic>{
          ...note,
          'fields': <String, String>{'expression': '猫'},
          'sentence': '猫が走る。',
        },
      );
      expect(out['result'], 'success');
      expect(out['canUndo'], isTrue);
      expect(cards.overwrites.single.$1.noteId, 7);
      expect(cards.overwrites.single.$2.sentence, '猫が走る。');
      expect(mining.plainFields, isNull);
      expect(mining.immersionPayload, isNull);
      expect(await post('/api/anki/overwrite/undo', note), <String, dynamic>{
        'ok': true,
        'message': '已恢复',
        'canUndo': false,
      });
    });

    test('已有卡片端点：没点名笔记回 400；主机没有这项能力回 404、不新建', () async {
      await startServer(apiKey: 'k123', withCards: true);
      final HttpClientResponse bad = await _post(
        server.port,
        '/api/anki/overwrite',
        <String, dynamic>{
          'fields': <String, String>{'expression': '猫'},
        },
        auth: _basic('k123'),
      );
      expect(bad.statusCode, 400);
      await server.stop();

      await startServer(apiKey: 'k123');
      mining.dupResult = true;
      for (final String path in kRemoteExistingCardPaths) {
        final HttpClientResponse resp = await _post(
          server.port,
          path,
          <String, dynamic>{
            'noteId': 7,
            'noteCollection': 'c',
            'expression': '猫',
            'fields': <String, String>{'expression': '猫'},
          },
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 404, reason: path);
      }
      expect(mining.plainFields, isNull);
      final Map<String, dynamic> dup = await _json(
        await _post(server.port, '/api/duplicate', <String, dynamic>{
          'expression': '猫',
        }, auth: _basic('k123')),
      );
      expect(dup.containsKey('manageable'), isFalse);
    });

    test('/api/lookup/dictionary works with Basic auth', () async {
      await startServer(apiKey: 'k123');
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/lookup/dictionary',
        <String, dynamic>{'term': '走る', 'record': false},
        auth: _basic('k123'),
      );
      expect(resp.statusCode, 200);
      final Map<String, dynamic> j = await _json(resp);
      expect(j['type'], 'dictionaryResult');
      expect(lookup.lastTerm, '走る');
      expect((j['result'] as Map<String, dynamic>)['searchTerm'], '走る');
      expect(j['popupJson'], contains('走る'));
    });

    test(
      '/api/extension/status identifies Fushi on the configured port',
      () async {
        await startServer(apiKey: 'k123');
        final HttpClientResponse resp = await _post(
          server.port,
          '/api/extension/status',
          <String, dynamic>{},
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 200);
        final Map<String, dynamic> j = await _json(resp);
        expect(j['app'], 'fushi');
        expect(j['ready'], true);
        expect(j['port'], server.port);
      },
    );

    test(
      'popupOnly returns only bestLength while default keeps full result',
      () async {
        await startServer(apiKey: 'k123');

        final Map<String, dynamic> compact = await _json(
          await _post(server.port, '/api/lookup/dictionary', <String, dynamic>{
            'term': '見る',
            'record': false,
            'popupOnly': true,
          }, auth: _basic('k123')),
        );
        expect(compact['result'], <String, dynamic>{'bestLength': 0});
        expect(compact['popupJson'], contains('見る'));
        expect(lookup.popupLookupCount, 1);
        expect(lookup.fullLookupCount, 0);

        final Map<String, dynamic> full = await _json(
          await _post(server.port, '/api/lookup/dictionary', <String, dynamic>{
            'term': '見る',
            'record': false,
          }, auth: _basic('k123')),
        );
        expect((full['result'] as Map<String, dynamic>)['searchTerm'], '見る');
        expect(lookup.fullLookupCount, 1);
      },
    );

    test('lookup response carries popup size vars from themeColorsProvider '
        '(TODO-1185)', () async {
      // TODO-1185 follow-up：浏览器扩展弹窗尺寸跟随 app 内弹窗尺寸设置。app 注入的
      // browserExtensionThemeColors 把用户配置的 popupMaxWidth/Height 作为
      // --fushi-popup-max-width / --fushi-popup-max-height 放进查词响应 theme 字段，
      // content.js 逐项 setProperty 到 #entries-container，content.css 同名 var(...) 消费。
      Map<String, String> provider(String? _) => <String, String>{
        '--md-primary': 'rgb(1, 2, 3)',
        '--fushi-popup-max-width': '520px',
        '--fushi-popup-max-height': '640px',
      };
      await startServer(apiKey: 'k123', themeColorsProvider: provider);
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/lookup/dictionary',
        <String, dynamic>{'term': '猫', 'record': false},
        auth: _basic('k123'),
      );
      expect(resp.statusCode, 200);
      final Map<String, dynamic> j = await _json(resp);
      final Map<String, dynamic> theme = j['theme'] as Map<String, dynamic>;
      expect(theme['--fushi-popup-max-width'], '520px');
      expect(theme['--fushi-popup-max-height'], '640px');
    });

    test(
      'lookup response omits theme when provider absent (backward compat)',
      () async {
        await startServer(apiKey: 'k123');
        final HttpClientResponse resp = await _post(
          server.port,
          '/api/lookup/dictionary',
          <String, dynamic>{'term': '猫', 'record': false},
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 200);
        final Map<String, dynamic> j = await _json(resp);
        // 无 provider（旧 app / server 未注入）→ 不带 theme，扩展 CSS 回落默认 400x360。
        expect(j.containsKey('theme'), isFalse);
      },
    );

    test('lookup response carries appLocale from provider and omits it when '
        'absent', () async {
      // app 当前 UI 语言随查词响应下发（Slang languageTag），扩展据此选文案；
      // 未注入（旧 app / sync host）→ 不带字段，扩展回落浏览器语言。
      await startServer(apiKey: 'k123', appLocaleProvider: () => 'ja');
      final Map<String, dynamic> j = await _json(
        await _post(server.port, '/api/lookup/dictionary', <String, dynamic>{
          'term': '猫',
          'record': false,
        }, auth: _basic('k123')),
      );
      expect(j['appLocale'], 'ja');

      await server.stop();
      await startServer(apiKey: 'k123');
      final Map<String, dynamic> j2 = await _json(
        await _post(server.port, '/api/lookup/dictionary', <String, dynamic>{
          'term': '猫',
          'record': false,
        }, auth: _basic('k123')),
      );
      expect(j2.containsKey('appLocale'), isFalse);
    });

    // 扩展「主题：跟随 / 浅色 / 深色」设置：显式明暗随查词请求体 `colorScheme` 送到
    // app，provider 按它生成变量；缺省 / 非法值一律 null = 跟随 app 当前明暗。
    test(
      'lookup request colorScheme is forwarded to themeColorsProvider',
      () async {
        final List<String?> received = <String?>[];
        Map<String, String> provider(String? colorScheme) {
          received.add(colorScheme);
          return <String, String>{'--fushi-color-scheme': colorScheme ?? 'app'};
        }

        await startServer(apiKey: 'k123', themeColorsProvider: provider);
        Future<Map<String, dynamic>> lookup(Map<String, dynamic> extra) async =>
            _json(
              await _post(
                server.port,
                '/api/lookup/dictionary',
                <String, dynamic>{'term': '猫', 'record': false, ...extra},
                auth: _basic('k123'),
              ),
            );

        // 显式深色 / 浅色原样到达 provider。
        final Map<String, dynamic> dark = await lookup(<String, dynamic>{
          'colorScheme': 'dark',
        });
        expect(
          (dark['theme'] as Map<String, dynamic>)['--fushi-color-scheme'],
          'dark',
        );
        final Map<String, dynamic> light = await lookup(<String, dynamic>{
          'colorScheme': 'light',
        });
        expect(
          (light['theme'] as Map<String, dynamic>)['--fushi-color-scheme'],
          'light',
        );
        // 缺省（旧扩展 / 跟随）→ null。
        await lookup(<String, dynamic>{});
        // 非法值（别的字符串 / 非字符串）→ 当 null，不让扩展随便塞值。
        await lookup(<String, dynamic>{'colorScheme': 'auto'});
        await lookup(<String, dynamic>{'colorScheme': 1});
        await lookup(<String, dynamic>{'colorScheme': null});
        expect(received, <String?>['dark', 'light', null, null, null, null]);
      },
    );

    test('lookup response carries extensionBuild from provider and omits it '
        'when absent (BUG-726)', () async {
      // BUG-726：扩展自更新信号。app 把内置扩展内容指纹随查词响应下发（extensionBuild），
      // 扩展 background 与自身 FUSHI_DEFAULTS.build 比对，不一致即 runtime.reload 拉新。
      await startServer(apiKey: 'k123', extensionBuildProvider: () => 'abc123');
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/lookup/dictionary',
        <String, dynamic>{'term': '猫', 'record': false},
        auth: _basic('k123'),
      );
      expect(resp.statusCode, 200);
      final Map<String, dynamic> j = await _json(resp);
      expect(j['extensionBuild'], 'abc123');

      // 未注入（旧 app / sync host）→ 不带该字段（向后兼容：旧扩展代码不受影响）。
      await server.stop();
      await startServer(apiKey: 'k123');
      final Map<String, dynamic> j2 = await _json(
        await _post(server.port, '/api/lookup/dictionary', <String, dynamic>{
          'term': '猫',
          'record': false,
        }, auth: _basic('k123')),
      );
      expect(j2.containsKey('extensionBuild'), isFalse);
    });

    test('扩展制卡按钮仅下发槽位，查重和两种落卡按最新配置解析', () async {
      await startServer(apiKey: 'k123');
      const PopupMiningScheme scheme = PopupMiningScheme(
        id: 'abc',
        label: '例句',
        deckName: 'private-deck',
      );
      mining.headerButtons = PopupHeaderButtonsConfig.defaults.withScheme(
        scheme,
      );
      Future<HttpClientResponse> post(String path, Map<String, dynamic> body) =>
          _post(server.port, path, body, auth: _basic('k123'));
      final Map<String, dynamic> lookup = await _json(
        await post('/api/lookup/dictionary', <String, dynamic>{
          'term': '猫',
          'record': false,
        }),
      );
      final Map<String, dynamic> buttons =
          lookup['headerButtons'] as Map<String, dynamic>;
      expect(buttons['schemes'], <String, Object?>{
        scheme.slot: <String, Object?>{
          'label': '例句',
          'overrides': <String, String>{'miningButtonId': scheme.slot},
        },
      });
      expect(jsonEncode(buttons), isNot(contains('private-deck')));
      mining.headerButtons = mining.headerButtons.withScheme(
        scheme.copyWith(deckName: 'updated+本%20'),
      );
      final Map<String, dynamic> request = <String, dynamic>{
        'miningButtonId': scheme.slot,
        'expression': '本',
        'fields': <String, String>{
          'expression': '本',
          'miningOverrides': '{"deckName":"forged"}',
        },
      };
      mining.dupResult = true;
      expect(
        (await _json(await post('/api/duplicate', request)))['duplicate'],
        isTrue,
      );
      expect(mining.duplicateOverrides?.deckName, 'updated+本%20');
      expect(
        (await _json(await post('/api/mine', request)))['result'],
        'success',
      );
      expect(
        MiningRequestOverrides.readFrom(mining.plainFields!)?.deckName,
        'updated+本%20',
      );
      expect(
        (await _json(
          await post('/api/mine', <String, dynamic>{
            ...request,
            'screenshotBase64': 'SU1H',
          }),
        ))['result'],
        'success',
      );
      expect(
        MiningRequestOverrides.readFrom(
          mining.immersionPayload!.fields,
        )?.deckName,
        'updated+本%20',
      );
      mining.plainFields = null;
      mining.duplicateOverrides = null;
      for (final PopupHeaderButtonsConfig config in <PopupHeaderButtonsConfig>[
        mining.headerButtons.withTier(
          scheme.slot,
          PopupHeaderButtonTier.hidden,
        ),
        PopupHeaderButtonsConfig.defaults,
      ]) {
        mining.headerButtons = config;
        for (final String path in <String>['/api/mine', '/api/duplicate']) {
          final HttpClientResponse rejected = await post(path, request);
          expect(rejected.statusCode, 409);
          await rejected.drain<void>();
        }
      }
      expect(mining.plainFields, isNull);
      expect(mining.duplicateOverrides, isNull);
    });

    test('/api/mine with screenshot routes to mineImmersion', () async {
      await startServer(apiKey: 'k123');
      final String shot = base64Encode(Uint8List.fromList(<int>[1, 2, 3]));
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/mine',
        <String, dynamic>{
          'fields': <String, String>{'expression': '走る'},
          'sentence': '走り出した。',
          'timestampMs': 1234,
          'netflixVideoId': '81',
          'screenshotBase64': shot,
        },
        auth: _basic('k123'),
      );
      expect(resp.statusCode, 200);
      final Map<String, dynamic> j = await _json(resp);
      expect(j['result'], 'success');
      expect(mining.immersionPayload, isNotNull);
      expect(mining.immersionPayload!.screenshotBytes, <int>[1, 2, 3]);
      expect(mining.plainFields, isNull); // 未走纯文本回落
    });

    test('/api/mine plain text routes to mineEntry', () async {
      await startServer(apiKey: 'k123');
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/mine',
        <String, dynamic>{
          'fields': <String, String>{'expression': '本'},
          'sentence': '本を読む。',
        },
        auth: _basic('k123'),
      );
      expect(resp.statusCode, 200);
      expect((await _json(resp))['result'], 'success');
      expect(mining.plainFields, isNotNull);
      expect(mining.immersionPayload, isNull);
    });

    // 反馈 PtsjrnVmH9：扩展在统计中的网页视频页上查词 / 制卡，请求体带 `study`
    // （该标签页正在统计的视频）→ 有结果的查词、新卡落成各回调一次 sink；没带 / 不合
    // 契约 / 查不到 / 重复卡都不回调，请求本身照常。
    group('PtsjrnVmH9 扩展查词 / 制卡归属网页视频', () {
      late List<(String, String, BrowserVideoStudyActivity)> got;

      Future<void> startWithSink() async {
        got = <(String, String, BrowserVideoStudyActivity)>[];
        await startServer(
          apiKey: 'k123',
          onExtensionStudyActivity:
              (
                BrowserVideoStudyIdentity id,
                BrowserVideoStudyActivity activity,
              ) => got.add((id.mediaKey, id.title, activity)),
        );
      }

      const Map<String, dynamic> study = <String, dynamic>{
        'mediaKey': 'web:yt-abc',
        'title': '動画A',
      };

      test('有结果的查词带 study → 记一次 lookup', () async {
        await startWithSink();
        final HttpClientResponse resp = await _post(
          server.port,
          '/api/lookup/dictionary',
          <String, dynamic>{'term': '走る', 'popupOnly': true, 'study': study},
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 200);
        expect((await _json(resp))['popupJson'], contains('走る'));
        expect(got, <(String, String, BrowserVideoStudyActivity)>[
          ('web:yt-abc', '動画A', BrowserVideoStudyActivity.lookup),
        ]);
      });

      test('不带 study / study 不合契约 / 查不到 → 不记', () async {
        await startWithSink();
        for (final Map<String, dynamic> body in <Map<String, dynamic>>[
          <String, dynamic>{'term': '走る'},
          <String, dynamic>{
            'term': '走る',
            'study': <String, dynamic>{'mediaKey': ''},
          },
          <String, dynamic>{'term': '走る', 'study': 'web:yt-abc'},
        ]) {
          final HttpClientResponse resp = await _post(
            server.port,
            '/api/lookup/dictionary',
            body,
            auth: _basic('k123'),
          );
          expect(resp.statusCode, 200);
          await _json(resp);
        }
        lookup.noMatch = true;
        final HttpClientResponse miss = await _post(
          server.port,
          '/api/lookup/dictionary',
          <String, dynamic>{'term': 'zzz', 'study': study},
          auth: _basic('k123'),
        );
        expect(miss.statusCode, 200);
        expect((await _json(miss))['popupJson'], isNull);
        expect(got, isEmpty);
      });

      test('新卡落成带 study → 记一次 mine；重复卡不记', () async {
        await startWithSink();
        final HttpClientResponse ok = await _post(
          server.port,
          '/api/mine',
          <String, dynamic>{
            'fields': <String, String>{'expression': '本'},
            'sentence': '本を読む。',
            'study': study,
          },
          auth: _basic('k123'),
        );
        expect((await _json(ok))['result'], 'success');
        expect(got, <(String, String, BrowserVideoStudyActivity)>[
          ('web:yt-abc', '動画A', BrowserVideoStudyActivity.mine),
        ]);
        mining.plainResult = 'duplicate';
        final HttpClientResponse dup = await _post(
          server.port,
          '/api/mine',
          <String, dynamic>{
            'fields': <String, String>{'expression': '本'},
            'sentence': '本を読む。',
            'study': study,
          },
          auth: _basic('k123'),
        );
        expect((await _json(dup))['result'], 'duplicate');
        expect(got, hasLength(1));
      });
    });

    // BUG-2189：扩展入队时冻进 fields.audio 的是本机签发的 5 分钟短命 token URL；Netflix /
    // YouTube 批量队列几十分钟后才「生成全部」→ token 早被 prune → Anki 抓 404 → 卡建好但
    // 单词音频空。制卡时必须把它换成自包含 data: URI。
    group('BUG-2189 /api/mine 单词音频 token → 自包含 data URI', () {
      test('token 已过期/未知 → 按 expression+reading 重解析成 data URI', () async {
        await startServer(apiKey: 'k123');
        lookup.audioResult = RemoteAudioLookup(
          bytes: Uint8List.fromList(<int>[1, 2, 3]),
          contentType: 'audio/mpeg',
        );
        final HttpClientResponse resp = await _post(
          server.port,
          '/api/mine',
          <String, dynamic>{
            'fields': <String, String>{
              'expression': '鼠',
              'reading': 'ねずみ',
              'audio':
                  'http://127.0.0.1:${server.port}'
                  '/api/lookup/audio/file?id=expired-token',
            },
            'sentence': '鼠が走る。',
          },
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 200);
        expect((await _json(resp))['result'], 'success');
        expect(lookup.lastAudio?.expression, '鼠');
        expect(lookup.lastAudio?.reading, 'ねずみ');
        expect(
          mining.plainFields!['audio'],
          'data:audio/mpeg;base64,${base64Encode(<int>[1, 2, 3])}',
        );
        // 其余字段原样。
        expect(mining.plainFields!['expression'], '鼠');
      });

      test('token 仍活 → 直接用 token 字节，不再打音频后端', () async {
        await startServer(apiKey: 'k123');
        lookup.audioResult = RemoteAudioLookup(
          bytes: Uint8List.fromList(<int>[9, 8, 7]),
          contentType: 'audio/ogg',
        );
        final HttpClientResponse issue = await _post(
          server.port,
          '/api/lookup/audio',
          <String, dynamic>{'expression': '鼠', 'reading': 'ねずみ'},
          auth: _basic('k123'),
        );
        final String url = (await _json(issue))['url'] as String;
        lookup.lastAudio = null;
        lookup.audioResult = null; // 后端此刻若被打到会得 null → 断言能分辨
        final HttpClientResponse resp = await _post(
          server.port,
          '/api/mine',
          <String, dynamic>{
            'fields': <String, String>{
              'expression': '鼠',
              'reading': 'ねずみ',
              'audio': url,
            },
            'sentence': '鼠が走る。',
          },
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 200);
        expect(
          mining.plainFields!['audio'],
          'data:audio/ogg;base64,${base64Encode(<int>[9, 8, 7])}',
        );
        expect(lookup.lastAudio, isNull);
      });

      test('token 过期且音频库无此词 → 不往下传引用，回包说明缺音频（BUG-6809）', () async {
        await startServer(apiKey: 'k123');
        lookup.audioResult = null;
        const String stale = 'http://127.0.0.1:1/api/lookup/audio/file?id=gone';
        final HttpClientResponse resp = await _post(
          server.port,
          '/api/mine',
          <String, dynamic>{
            'fields': <String, String>{'expression': '鼠', 'audio': stale},
            'sentence': '',
          },
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 200);
        expect(mining.plainFields!['audio'], '');
        expect(
          (await _json(resp))['message'],
          startsWith('Word audio unavailable'),
        );
      });

      test('data: 原样透传；主机文件路径 / 内网地址换成本机音频源的字节（BUG-6809）', () async {
        await startServer(apiKey: 'k123');
        lookup.audioResult = RemoteAudioLookup(
          bytes: Uint8List.fromList(<int>[1]),
          contentType: 'audio/mpeg',
        );
        for (final (String ref, bool own) in <(String, bool)>[
          ('data:audio/mpeg;base64,Ag==', false),
          ('/etc/passwd', true),
          ('http://127.0.0.1:${server.port}/api/status', true),
        ]) {
          lookup.lastAudio = null;
          final HttpClientResponse resp = await _post(
            server.port,
            '/api/mine',
            <String, dynamic>{
              'fields': <String, String>{'expression': '鼠', 'audio': ref},
              'sentence': '',
            },
            auth: _basic('k123'),
          );
          expect(resp.statusCode, 200);
          expect(
            mining.plainFields!['audio'],
            own ? 'data:audio/mpeg;base64,AQ==' : ref,
          );
          expect(lookup.lastAudio?.expression, own ? '鼠' : isNull);
        }
      });

      // BUG-2573：上面几条用例的音频只有 1~3 字节（base64 是 `AQID` / `CAgH` 之流），
      // **不含 base64 字母表里的 `+`**，恰好绕开了 `_normalizeIncomingText` 的
      // 「孤立 `+` → 空格」还原。真实单词音频是几 KB，base64 里几十个 `+` 全被换成
      // 空格 → 落卡侧 `UriData.parse` 抛 Invalid base64 data → 单词音频静默丢失。
      // 这条用真实长度载荷，端到端断言「制卡时音频字节原样落地」。
      test('真实长度音频（base64 含 +）经 /api/mine 后仍可解码出原字节', () async {
        await startServer(apiKey: 'k123');
        final Uint8List audio = Uint8List.fromList(
          List<int>.generate(1024, (int i) => (i * 7919 + 13) % 256),
        );
        final String b64 = base64Encode(audio);
        expect(b64, contains('+'), reason: '构造必须含 + 才覆盖得到本 bug（短音频碰不到）');
        lookup.audioResult = RemoteAudioLookup(
          bytes: audio,
          contentType: 'audio/mpeg',
        );

        final HttpClientResponse resp = await _post(
          server.port,
          '/api/mine',
          <String, dynamic>{
            'fields': <String, String>{
              'expression': '鼠',
              'reading': 'ねずみ',
              'audio':
                  'http://127.0.0.1:${server.port}'
                  '/api/lookup/audio/file?id=expired-token',
            },
            'sentence': '鼠が走る。',
          },
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 200);
        final String? landed = mining.plainFields!['audio'];
        expect(landed, startsWith('data:audio/mpeg;base64,'));
        // 落卡侧真实解码路径：解不出字节 = 卡片没有单词音频。
        final AnkiAudioData? decoded = AnkiAudioRef.decodeDataUri(landed!);
        expect(
          decoded,
          isNotNull,
          reason:
              '解码失败 = 落卡侧 AudioFetchOutcome.none() '
              '= ExpressionAudio 空',
        );
        expect(decoded!.bytes, audio);
      });

      test('沉浸制卡（clip 路径）同样改写 fields.audio', () async {
        await startServer(apiKey: 'k123');
        lookup.audioResult = RemoteAudioLookup(
          bytes: Uint8List.fromList(<int>[4, 5]),
          contentType: 'audio/mpeg',
        );
        final HttpClientResponse resp = await _post(
          server.port,
          '/api/mine',
          <String, dynamic>{
            'fields': <String, String>{
              'expression': '鼠',
              'reading': 'ねずみ',
              'audio':
                  'http://localhost:19633'
                  '/api/lookup/audio/file?id=expired',
            },
            'sentence': '鼠が走る。',
            'youtubeVideoId': 'abc',
            'clipStartMs': 1000,
            'clipEndMs': 2500,
          },
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 200);
        expect(mining.immersionPayload, isNotNull);
        expect(
          mining.immersionPayload!.fields['audio'],
          'data:audio/mpeg;base64,${base64Encode(<int>[4, 5])}',
        );
      });
    });

    test('wrong token → 401', () async {
      await startServer(apiKey: 'k123');
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/lookup/dictionary',
        <String, dynamic>{'term': '走る'},
        auth: _basic('WRONG'),
      );
      expect(resp.statusCode, 401);
      await resp.drain<void>();
    });

    test(
      'no api key configured → auth skipped (extension still works)',
      () async {
        await startServer(apiKey: null);
        final HttpClientResponse resp = await _post(
          server.port,
          '/api/lookup/dictionary',
          <String, dynamic>{'term': '猫'},
          auth: _basic(''),
        );
        expect(resp.statusCode, 200);
        expect((await _json(resp))['type'], 'dictionaryResult');
      },
    );

    test('mine without fields → 400', () async {
      await startServer(apiKey: null);
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/mine',
        <String, dynamic>{'sentence': 'no fields'},
      );
      expect(resp.statusCode, 400);
      await resp.drain<void>();
    });

    test('/api/mine/preview：回各字段；主机没有这项能力 → 404，扩展据此提示更新', () async {
      const Map<String, dynamic> body = <String, dynamic>{
        'fields': <String, dynamic>{'expression': '猫'},
        'sentence': '猫だ',
      };
      await startServer(apiKey: null);
      final HttpClientResponse off = await _post(
        server.port,
        '/api/mine/preview',
        body,
      );
      expect(off.statusCode, 404);
      await off.drain<void>();
      await server.stop();

      await startServer(apiKey: null, withCards: true);
      final HttpClientResponse on = await _post(
        server.port,
        '/api/mine/preview',
        body,
      );
      expect(on.statusCode, 200);
      expect((await _json(on))['fields'], <Object?>[
        <String, Object?>{'name': 'Word', 'value': '猫|猫だ', 'suggested': true},
      ]);
    });

    test('/api/duplicate returns real duplicate flag (TODO-1176)', () async {
      await startServer(apiKey: 'k123');
      mining.dupResult = true;
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/duplicate',
        <String, dynamic>{'expression': '走る', 'reading': 'はしる'},
        auth: _basic('k123'),
      );
      expect(resp.statusCode, 200);
      expect((await _json(resp))['duplicate'], true);
      expect(mining.lastDupExpression, '走る');
      expect(mining.lastDupReading, 'はしる');
    });

    test(
      '/api/duplicate empty expression → false without hitting backend',
      () async {
        await startServer(apiKey: 'k123');
        mining.dupResult = true;
        final HttpClientResponse resp = await _post(
          server.port,
          '/api/duplicate',
          <String, dynamic>{'expression': ''},
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 200);
        expect((await _json(resp))['duplicate'], false);
        expect(mining.lastDupExpression, isNull);
      },
    );

    test('单词音频①②：/api/lookup/audio 返 file url，GET file 免鉴权返字节', () async {
      await startServer(apiKey: 'k123');
      lookup.audioResult = RemoteAudioLookup(
        bytes: Uint8List.fromList(<int>[9, 8, 7]),
        contentType: 'audio/mpeg',
      );
      final HttpClientResponse resp =
          await _post(server.port, '/api/lookup/audio', <String, dynamic>{
            'expression': '走る',
            'reading': 'はしる',
            'matched': '走って',
            'dictionary': 'JMdict',
          }, auth: _basic('k123'));
      expect(resp.statusCode, 200);
      final Map<String, dynamic> j = await _json(resp);
      expect(j['type'], 'audioResult');
      expect(j['contentType'], 'audio/mpeg');
      // BUG-5946：词条上下文整个原样交给 lookupAudio（TTS 兜底按词典语言念）。
      expect(
        lookup.lastAudio,
        const WordAudioRequest(
          expression: '走る',
          reading: 'はしる',
          matched: '走って',
          dictionaryName: 'JMdict',
        ),
      );
      final String url = j['url'] as String;
      expect(url, contains('/api/lookup/audio/file?id='));
      // 文件端点裸 GET（HTML5 Audio 无 Authorization）→ 免鉴权返回字节。
      final HttpClientResponse fileResp = await _get(url);
      expect(fileResp.statusCode, 200);
      expect(fileResp.headers.contentType.toString(), contains('audio/mpeg'));
      expect(await _collectBytes(fileResp), <int>[9, 8, 7]);
    });

    test('/api/lookup/audio 未命中 → url null（弹窗降级 ✕）', () async {
      await startServer(apiKey: 'k123');
      lookup.audioResult = null;
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/lookup/audio',
        <String, dynamic>{'expression': '走る', 'reading': 'はしる'},
        auth: _basic('k123'),
      );
      expect(resp.statusCode, 200);
      final Map<String, dynamic> j = await _json(resp);
      expect(j['type'], 'audioResult');
      expect(j['url'], isNull);
    });

    test('/api/lookup/audio 空 expression → url null（不打后端）', () async {
      await startServer(apiKey: 'k123');
      lookup.audioResult = RemoteAudioLookup(
        bytes: Uint8List.fromList(<int>[1]),
        contentType: 'audio/mpeg',
      );
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/lookup/audio',
        <String, dynamic>{'expression': ''},
        auth: _basic('k123'),
      );
      expect(resp.statusCode, 200);
      expect((await _json(resp))['url'], isNull);
      expect(lookup.lastAudio, isNull);
    });

    // 本服务器没有端点表：「制卡没接」由它自己的分发判一遍（共享正文 RemoteLookupRoutes 只收非空
    // service）。回包是扩展协议既有的 404 文本，先于读请求体。
    test(
      '制卡没接：/api/mine、/api/mine/forward、/api/anki/note-type/* → 404 Mining off',
      () async {
        await startServer(apiKey: 'k123', withMining: false);
        for (final String path in <String>[
          '/api/mine',
          '/api/mine/forward',
          '/api/anki/note-type/read',
          '/api/anki/note-type/styling',
          '/api/anki/note-type/templates',
        ]) {
          final HttpClientResponse resp = await _post(
            server.port,
            path,
            <String, dynamic>{},
            auth: _basic('k123'),
          );
          expect(resp.statusCode, 404, reason: path);
          expect(await resp.transform(utf8.decoder).join(), 'Mining off');
        }
      },
    );

    test('/api/lookup/audio/file 未知 id → 404', () async {
      await startServer(apiKey: 'k123');
      final HttpClientResponse resp = await _get(
        'http://127.0.0.1:${server.port}/api/lookup/audio/file?id=nope',
      );
      expect(resp.statusCode, 404);
      await resp.drain<void>();
    });

    test('查词响应带 audioSources（provider 非空 → 渲染 ♪ 按钮）', () async {
      await startServer(
        apiKey: 'k123',
        audioSourcesProvider: () => lookupWordAudioEntries(
          enabledSources: const <String>['hibiki://audio'],
          prefs: MemoryPrefStore(),
          lookupLanguage: null,
        ),
      );
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/lookup/dictionary',
        <String, dynamic>{'term': '猫', 'record': false},
        auth: _basic('k123'),
      );
      expect(resp.statusCode, 200);
      final Map<String, dynamic> j = await _json(resp);
      expect(j['audioSources'], <String>['hibiki://audio']);
    });

    test('查词响应无 provider 时省略 audioSources（向后兼容）', () async {
      await startServer(apiKey: 'k123');
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/lookup/dictionary',
        <String, dynamic>{'term': '猫', 'record': false},
        auth: _basic('k123'),
      );
      expect(resp.statusCode, 200);
      expect((await _json(resp)).containsKey('audioSources'), isFalse);
    });

    // Issue #1409：扩展弹窗 ↗「在 Anki 中打开」此前没有端点，bridge-shim 恒回 null → 永远
    // 提示打不开。端点回的 outcome 名必须正是 popup.js openWordInAnki 认的三态。
    for (final AnkiOpenWordOutcome outcome in AnkiOpenWordOutcome.values) {
      test('/api/anki/open 回 outcome=${outcome.name}（#1409）', () async {
        await startServer(apiKey: 'k123');
        mining.openResult = outcome;
        final HttpClientResponse resp = await _post(
          server.port,
          '/api/anki/open',
          <String, dynamic>{'expression': '走る', 'reading': 'はしる'},
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 200);
        expect((await _json(resp))['outcome'], outcome.name);
        expect(mining.lastOpenExpression, '走る');
        expect(mining.lastOpenReading, 'はしる');
      });
    }

    test('/api/anki/open 三态名与 popup.js 认的字面量一致（#1409）', () {
      expect(
        AnkiOpenWordOutcome.values.map((AnkiOpenWordOutcome o) => o.name),
        unorderedEquals(<String>['opened', 'noMatch', 'failed']),
      );
    });

    test('/api/anki/open 缺 expression → 400，不打后端（#1409）', () async {
      await startServer(apiKey: 'k123');
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/anki/open',
        <String, dynamic>{'reading': 'はしる'},
        auth: _basic('k123'),
      );
      expect(resp.statusCode, 400);
      await resp.drain<void>();
      expect(mining.lastOpenExpression, isNull);
    });

    test('/api/anki/open 错 token → 401，不打后端（#1409）', () async {
      await startServer(apiKey: 'k123');
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/anki/open',
        <String, dynamic>{'expression': '猫'},
        auth: _basic('WRONG'),
      );
      expect(resp.statusCode, 401);
      await resp.drain<void>();
      expect(mining.lastOpenExpression, isNull);
    });

    test('/api/anki/open 刷新扩展 last-seen（#1409）', () async {
      int seen = 0;
      lookup = _FakeLookup();
      mining = _FakeMining();
      server = FushiApiServer(
        port: 0,
        lookupService: lookup,
        miningService: mining,
        tokenizer: tok,
        onExtensionSeen: () => seen++,
        apiKey: 'k123',
      );
      await server.start();
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/anki/open',
        <String, dynamic>{'expression': '猫'},
        auth: _basic('k123'),
      );
      expect(resp.statusCode, 200);
      await resp.drain<void>();
      expect(seen, 1);
    });

    test('/api/duplicate wrong token → 401', () async {
      await startServer(apiKey: 'k123');
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/duplicate',
        <String, dynamic>{'expression': '猫'},
        auth: _basic('WRONG'),
      );
      expect(resp.statusCode, 401);
      await resp.drain<void>();
    });

    // 弹窗尺寸精细化 Phase D：扩展拖角 resize 回写端点 /api/extension/popup-size。
    test(
      '/api/extension/popup-size 把原始尺寸交给 sink（未 clamp，clamp 在 app 侧）',
      () async {
        double? gotW;
        double? gotH;
        await startServer(
          apiKey: 'k123',
          onExtensionPopupSize: (double w, double h) {
            gotW = w;
            gotH = h;
          },
        );
        final HttpClientResponse resp = await _post(
          server.port,
          '/api/extension/popup-size',
          <String, dynamic>{'maxWidth': 720, 'maxHeight': 600},
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 200);
        expect((await _json(resp))['ok'], true);
        // server 不 clamp（透传原始值给 app 侧 resolveExtensionPopupSize）。
        expect(gotW, 720);
        expect(gotH, 600);
      },
    );

    test('/api/extension/popup-size 数值型 int/double 都接受', () async {
      double? gotW;
      double? gotH;
      await startServer(
        apiKey: 'k123',
        onExtensionPopupSize: (double w, double h) {
          gotW = w;
          gotH = h;
        },
      );
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/extension/popup-size',
        <String, dynamic>{'maxWidth': 640.5, 'maxHeight': 480},
        auth: _basic('k123'),
      );
      expect(resp.statusCode, 200);
      expect(gotW, 640.5);
      expect(gotH, 480.0);
    });

    test('/api/extension/popup-size 缺字段/类型错 → 400，不触发 sink', () async {
      bool called = false;
      await startServer(
        apiKey: 'k123',
        onExtensionPopupSize: (double w, double h) => called = true,
      );
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/extension/popup-size',
        <String, dynamic>{'maxWidth': 'wide'},
        auth: _basic('k123'),
      );
      expect(resp.statusCode, 400);
      await resp.drain<void>();
      expect(called, isFalse);
    });

    test(
      '/api/extension/popup-size 未注入 sink → 404（旧 app / 配对 host 向后兼容）',
      () async {
        await startServer(apiKey: 'k123'); // onExtensionPopupSize 缺省 null
        final HttpClientResponse resp = await _post(
          server.port,
          '/api/extension/popup-size',
          <String, dynamic>{'maxWidth': 720, 'maxHeight': 600},
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 404);
        await resp.drain<void>();
      },
    );

    test('/api/extension/popup-size 错 token → 401，不触发 sink（鉴权守卫）', () async {
      bool called = false;
      await startServer(
        apiKey: 'k123',
        onExtensionPopupSize: (double w, double h) => called = true,
      );
      final HttpClientResponse resp = await _post(
        server.port,
        '/api/extension/popup-size',
        <String, dynamic>{'maxWidth': 720, 'maxHeight': 600},
        auth: _basic('WRONG'),
      );
      expect(resp.statusCode, 401);
      await resp.drain<void>();
      expect(called, isFalse);
    });

    // 扩展网页视频沉浸时间 → 学习统计：POST /api/extension/study。与 popup-size 同一
    // 鉴权中间件、不进免鉴权白名单；体经 BrowserVideoSample.tryParse 校验后交 sink。
    group('/api/extension/study', () {
      const Map<String, dynamic> good = <String, dynamic>{
        'mediaKind': 'video',
        'mediaKey': 'web:yt-abc123',
        'title': '页面标题',
        'positionMs': 12345,
        'durationMs': 1400000,
        'playing': true,
        'speed': 1.5,
        'ended': false,
      };

      test('好体 → 200 且 sink 收到解析后的样本（mediaKey 原样、不加前缀）', () async {
        BrowserVideoSample? got;
        await startServer(
          apiKey: 'k123',
          onExtensionStudy: (BrowserVideoSample s) => got = s,
        );
        final HttpClientResponse resp = await _post(
          server.port,
          '/api/extension/study',
          good,
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 200);
        expect((await _json(resp))['ok'], true);
        expect(got, isNotNull);
        expect(got!.mediaKey, 'web:yt-abc123');
        expect(got!.title, '页面标题');
        expect(got!.positionMs, 12345);
        expect(got!.durationMs, 1400000);
        expect(got!.playing, isTrue);
        expect(got!.speed, 1.5);
        expect(got!.ended, isFalse);
      });

      test(
        '缺省字段取默认：durationMs null（直播）、speed 1.0、ended false、title 空串',
        () async {
          BrowserVideoSample? got;
          await startServer(
            apiKey: 'k123',
            onExtensionStudy: (BrowserVideoSample s) => got = s,
          );
          final HttpClientResponse resp = await _post(
            server.port,
            '/api/extension/study',
            <String, dynamic>{
              'mediaKind': 'video',
              'mediaKey': 'web:live',
              'positionMs': 0,
              'durationMs': null,
              'playing': false,
            },
            auth: _basic('k123'),
          );
          expect(resp.statusCode, 200);
          await resp.drain<void>();
          expect(got!.durationMs, isNull);
          expect(got!.speed, 1.0);
          expect(got!.ended, isFalse);
          expect(got!.title, '');
          expect(got!.displayTitle, 'web:live');
        },
      );

      test('坏体 → 400，不触发 sink', () async {
        int called = 0;
        await startServer(
          apiKey: 'k123',
          onExtensionStudy: (BrowserVideoSample s) => called++,
        );
        final List<Map<String, dynamic>> bad = <Map<String, dynamic>>[
          <String, dynamic>{...good, 'mediaKind': 'audio'},
          <String, dynamic>{...good}..remove('mediaKind'),
          <String, dynamic>{...good, 'mediaKey': ''},
          <String, dynamic>{...good, 'mediaKey': 7},
          <String, dynamic>{...good, 'positionMs': -1},
          <String, dynamic>{...good, 'positionMs': '12'},
          <String, dynamic>{...good, 'positionMs': 1.5},
          <String, dynamic>{...good}..remove('positionMs'),
          <String, dynamic>{...good, 'durationMs': 'x'},
          <String, dynamic>{...good, 'playing': 'yes'},
          <String, dynamic>{...good}..remove('playing'),
          <String, dynamic>{...good, 'speed': 0},
          <String, dynamic>{...good, 'speed': -1},
          <String, dynamic>{...good, 'ended': 1},
          <String, dynamic>{...good, 'title': 3},
        ];
        for (final Map<String, dynamic> body in bad) {
          final HttpClientResponse resp = await _post(
            server.port,
            '/api/extension/study',
            body,
            auth: _basic('k123'),
          );
          expect(resp.statusCode, 400, reason: jsonEncode(body));
          await resp.drain<void>();
        }
        expect(called, 0);
      });

      test('未注入 sink → 404（旧 app / 配对 host 向后兼容）', () async {
        await startServer(apiKey: 'k123');
        final HttpClientResponse resp = await _post(
          server.port,
          '/api/extension/study',
          good,
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 404);
        await resp.drain<void>();
      });

      test('错 token → 401，不触发 sink（写统计的入口绝不免鉴权）', () async {
        bool called = false;
        await startServer(
          apiKey: 'k123',
          onExtensionStudy: (BrowserVideoSample s) => called = true,
        );
        final HttpClientResponse resp = await _post(
          server.port,
          '/api/extension/study',
          good,
          auth: _basic('WRONG'),
        );
        expect(resp.statusCode, 401);
        await resp.drain<void>();
        expect(called, isFalse);
      });
    });

    // BUG-3141：扩展查词弹窗 ☆/★。此前扩展根本没有收藏端点，popup.js 的 favoriteEntry /
    // favoriteCheck 两个桥落空回 null → 点了图标不变、收藏夹没新行。
    group('/api/extension/favorite (BUG-3141)', () {
      test('toggle 体原样交 handler，回切换后的状态', () async {
        final List<ExtensionFavoriteRequest> got = <ExtensionFavoriteRequest>[];
        await startServer(
          apiKey: 'k123',
          onExtensionFavorite: (ExtensionFavoriteRequest r) async {
            got.add(r);
            return true;
          },
        );
        final HttpClientResponse resp = await _post(
          server.port,
          '/api/extension/favorite',
          <String, dynamic>{
            'toggle': true,
            'expression': '片栗',
            'reading': 'かたくり',
            'glossary': '早春の草本植物',
            'sentence': 'カタクリの花が咲いた。',
          },
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 200);
        expect((await _json(resp))['favorite'], true);
        expect(got, hasLength(1));
        expect(got.single.toggle, isTrue);
        expect(got.single.expression, '片栗');
        expect(got.single.reading, 'かたくり');
        expect(got.single.glossary, '早春の草本植物');
        expect(got.single.sentence, 'カタクリの花が咲いた。');
      });

      test('缺 toggle = 只读（favoriteCheck），handler 回 false 原样下发', () async {
        ExtensionFavoriteRequest? got;
        await startServer(
          apiKey: 'k123',
          onExtensionFavorite: (ExtensionFavoriteRequest r) async {
            got = r;
            return false;
          },
        );
        final HttpClientResponse resp = await _post(
          server.port,
          '/api/extension/favorite',
          <String, dynamic>{'expression': '片栗', 'reading': 'かたくり'},
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 200);
        expect((await _json(resp))['favorite'], false);
        expect(got!.toggle, isFalse);
        expect(got!.glossary, '');
      });

      test('词形为空 → 400，不触发 handler', () async {
        int called = 0;
        await startServer(
          apiKey: 'k123',
          onExtensionFavorite: (ExtensionFavoriteRequest r) async {
            called++;
            return true;
          },
        );
        for (final Map<String, dynamic> body in <Map<String, dynamic>>[
          <String, dynamic>{'toggle': true, 'expression': ''},
          <String, dynamic>{'toggle': true, 'expression': '   '},
          <String, dynamic>{'toggle': true, 'expression': 3},
          <String, dynamic>{'toggle': true},
        ]) {
          final HttpClientResponse resp = await _post(
            server.port,
            '/api/extension/favorite',
            body,
            auth: _basic('k123'),
          );
          expect(resp.statusCode, 400, reason: jsonEncode(body));
          await resp.drain<void>();
        }
        expect(called, 0);
      });

      test('未注入 handler → 404；错 token → 401', () async {
        await startServer(apiKey: 'k123');
        final HttpClientResponse missing = await _post(
          server.port,
          '/api/extension/favorite',
          <String, dynamic>{'toggle': true, 'expression': '片栗'},
          auth: _basic('k123'),
        );
        expect(missing.statusCode, 404);
        await missing.drain<void>();
        final HttpClientResponse denied = await _post(
          server.port,
          '/api/extension/favorite',
          <String, dynamic>{'toggle': true, 'expression': '片栗'},
          auth: _basic('WRONG'),
        );
        expect(denied.statusCode, 401);
        await denied.drain<void>();
      });
    });

    // 反馈 KGC1ifR1a3：扩展看网页视频时收藏当前句 / 视频本身（App 收藏夹同一份收藏句）。
    group('/api/extension/video-favorite (KGC1ifR1a3)', () {
      test('切换体解析后交 handler，回 {favorite, video, sentences}', () async {
        final List<ExtensionVideoFavoriteRequest> got =
            <ExtensionVideoFavoriteRequest>[];
        await startServer(
          apiKey: 'k123',
          onExtensionVideoFavorite: (ExtensionVideoFavoriteRequest r) async {
            got.add(r);
            return const ExtensionVideoFavoriteState(
              favorite: true,
              video: false,
              sentences: <WebVideoFavoritedLine>[
                WebVideoFavoritedLine(text: '夏が来た', startMs: 83000),
              ],
            );
          },
        );
        final HttpClientResponse resp = await _post(
          server.port,
          '/api/extension/video-favorite',
          <String, dynamic>{
            'op': 'toggle',
            'kind': 'sentence',
            'url': 'https://youtu.be/abc?t=5',
            'title': '歌 - YouTube',
            'text': '夏が来た',
            'startMs': 83000,
            'endMs': 85000,
          },
          auth: _basic('k123'),
        );
        expect(resp.statusCode, 200);
        expect(await _json(resp), <String, dynamic>{
          'favorite': true,
          'video': false,
          'sentences': <dynamic>[
            <String, dynamic>{'text': '夏が来た', 'startMs': 83000},
          ],
        });
        expect(got.single.toggle, isTrue);
        expect(got.single.url, 'https://www.youtube.com/watch?v=abc');
        expect(got.single.title, '歌');
      });

      test('不合契约 400 不触发 handler；未注入 404；错 token 401', () async {
        int called = 0;
        await startServer(
          apiKey: 'k123',
          onExtensionVideoFavorite: (ExtensionVideoFavoriteRequest r) async {
            called++;
            return const ExtensionVideoFavoriteState(
              video: false,
              sentences: <WebVideoFavoritedLine>[],
            );
          },
        );
        for (final Map<String, dynamic> body in <Map<String, dynamic>>[
          <String, dynamic>{'op': 'toggle', 'kind': 'video'},
          <String, dynamic>{
            'op': 'toggle',
            'kind': 'sentence',
            'url': 'https://a.jp/v',
          },
        ]) {
          final HttpClientResponse resp = await _post(
            server.port,
            '/api/extension/video-favorite',
            body,
            auth: _basic('k123'),
          );
          expect(resp.statusCode, 400, reason: jsonEncode(body));
          await resp.drain<void>();
        }
        expect(called, 0);
        final HttpClientResponse denied = await _post(
          server.port,
          '/api/extension/video-favorite',
          <String, dynamic>{'url': 'https://a.jp/v'},
          auth: _basic('WRONG'),
        );
        expect(denied.statusCode, 401);
        await denied.drain<void>();
        await server.stop();

        await startServer(apiKey: 'k123');
        final HttpClientResponse missing = await _post(
          server.port,
          '/api/extension/video-favorite',
          <String, dynamic>{'url': 'https://a.jp/v'},
          auth: _basic('k123'),
        );
        expect(missing.statusCode, 404);
        await missing.drain<void>();
      });
    });
  });
}

Future<List<List<TokenizedSegment>>> _noopTokenize(List<String> texts) async =>
    <List<TokenizedSegment>>[
      for (final String text in texts)
        <TokenizedSegment>[(text: text, reading: '')],
    ];
