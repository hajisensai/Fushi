import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/remote_lookup_routes.dart';
import 'package:shelf/shelf.dart' as shelf;

/// 查词弹窗「内容内搜索」的变形匹配（搜 take 命中 took）：词形还原只有一份——本机词典引擎的
/// `fushidicts_corpus_terms`（[lemmaTokensFor]）。本文件钉住：线格式解码、请求上限、
/// `/api/lookup/lemmas` 路由（浏览器扩展走它），以及每个加载 popup.js 的宿主都接上了
/// `popupLemmas` 桥（漏接一处 = 那个宿主静默退回子串匹配，别处测不出来）。
void main() {
  Uint8List wire(List<List<(int, int, String)>> segments) {
    final BytesBuilder b = BytesBuilder();
    void u32(int v) {
      final ByteData d = ByteData(4)..setUint32(0, v, Endian.little);
      b.add(d.buffer.asUint8List());
    }

    for (final List<(int, int, String)> tokens in segments) {
      u32(tokens.length);
      for (final (int start, int length, String lemma) in tokens) {
        final List<int> bytes = utf8.encode(lemma);
        u32(start);
        u32(length);
        u32(bytes.length);
        b.add(bytes);
      }
    }
    return b.toBytes();
  }

  group('codec', () {
    test('decodes the native corpus-terms wire format', () {
      final List<List<LemmaToken>> out = decodeCorpusTermBytes(
        wire(<List<(int, int, String)>>[
          <(int, int, String)>[(0, 4, 'take')],
          <(int, int, String)>[],
          <(int, int, String)>[(0, 1, '猫'), (2, 2, 'する')],
        ]),
        3,
      );
      expect(out, hasLength(3));
      expect(out[0].single, (start: 0, length: 4, lemma: 'take'));
      expect(out[1], isEmpty);
      expect(out[2].last, (start: 2, length: 2, lemma: 'する'));
    });

    test('truncated wire throws instead of reading garbage', () {
      final Uint8List full = wire(<List<(int, int, String)>>[
        <(int, int, String)>[(0, 4, 'take')],
      ]);
      expect(
        () => decodeCorpusTermBytes(
          Uint8List.sublistView(full, 0, full.length - 2),
          1,
        ),
        throwsFormatException,
      );
    });

    test('request limits reject instead of truncating', () {
      expect(
        parseLemmaTokensRequest(<String, Object?>{
          'texts': <String>['a', 'b'],
        }),
        <String>['a', 'b'],
      );
      expect(parseLemmaTokensRequest(null), isNull);
      expect(parseLemmaTokensRequest(<String, Object?>{'texts': 'a'}), isNull);
      expect(
        parseLemmaTokensRequest(<String, Object?>{
          'texts': <Object?>['a', 1],
        }),
        isNull,
      );
      expect(
        parseLemmaTokensRequest(<String, Object?>{
          'texts': List<String>.filled(kLemmaTokensMaxTexts + 1, 'a'),
        }),
        isNull,
      );
      expect(
        parseLemmaTokensRequest(<String, Object?>{
          'texts': <String>['x' * (kLemmaTokensMaxChars + 1)],
        }),
        isNull,
      );
    });

    test('JSON round trip', () {
      final List<List<LemmaToken>> tokens = <List<LemmaToken>>[
        <LemmaToken>[(start: 0, length: 4, lemma: 'take')],
        <LemmaToken>[],
      ];
      final Object? json = jsonDecode(
        jsonEncode(lemmaTokensToJson(tokens)['tokens']),
      );
      expect(lemmaTokensFromJson(json), tokens);
      expect(lemmaTokensToJson(null), <String, Object?>{'tokens': null});
      expect(
        lemmaTokensFromJson(<Object?>[
          <Object?>[1],
        ]),
        isNull,
      );
    });

    test(
      'bridge reply uses the injected resolver (remote result source)',
      () async {
        final List<List<String>> asked = <List<String>>[];
        final Map<String, Object?> reply = await popupLemmasBridgeReply(
          <String, Object?>{
            'texts': <String>['took'],
          },
          resolve: (List<String> texts) async {
            asked.add(texts);
            return <List<LemmaToken>>[
              <LemmaToken>[(start: 0, length: 4, lemma: 'take')],
            ];
          },
        );
        expect(asked, <List<String>>[
          <String>['took'],
        ]);
        expect(jsonDecode(jsonEncode(reply)), <String, Object?>{
          'tokens': <Object?>[
            <Object?>[
              <Object?>[0, 4, 'take'],
            ],
          ],
        });
        expect(await popupLemmasBridgeReply('bad'), <String, Object?>{
          'tokens': null,
        });
      },
    );
  });

  group('/api/lookup/lemmas', () {
    shelf.Request post(Object? body) => shelf.Request(
      'POST',
      Uri.parse('http://127.0.0.1:1/api/lookup/lemmas'),
      body: jsonEncode(body),
    );
    final RemoteLookupRoutes routes = RemoteLookupRoutes(
      audioTokens: RemoteAudioTokenStore(),
    );

    test('service with the capability answers in one batch', () async {
      final _LemmaLookup service = _LemmaLookup();
      final shelf.Response res = await routes.lemmas(
        post(<String, Object?>{
          'texts': <String>['took', 'food'],
        }),
        service,
      );
      expect(res.statusCode, 200);
      expect(jsonDecode(await res.readAsString()), <String, Object?>{
        'type': 'lemmaTokens',
        'tokens': <Object?>[
          <Object?>[
            <Object?>[0, 4, 'take'],
          ],
          <Object?>[],
        ],
      });
      expect(service.calls, 1);
    });

    test('service without the capability → tokens null', () async {
      final shelf.Response res = await routes.lemmas(
        post(<String, Object?>{
          'texts': <String>['took'],
        }),
        _PlainLookup(),
      );
      expect(jsonDecode(await res.readAsString()), <String, Object?>{
        'type': 'lemmaTokens',
        'tokens': null,
      });
    });
  });

  group('wiring guard: every popup.js host answers popupLemmas', () {
    String read(String path) => File(path).readAsStringSync();

    test('popup.js asks, every host answers', () {
      expect(
        read('assets/popup/popup.js'),
        contains("callHandler('popupLemmas'"),
      );
      expect(
        read('lib/src/pages/implementations/dictionary_popup_webview.dart'),
        contains("handlerName: 'popupLemmas'"),
      );
      expect(
        read('lib/src/lookup/overlay_bridge_handlers.dart'),
        contains("case 'popupLemmas':"),
      );
      expect(
        read('lib/src/pages/implementations/dict_style_preview.dart'),
        contains("  'popupLemmas',"),
      );
      expect(
        read('windows/runner/global_lookup_window.cpp'),
        contains(r'body.find("\"popupLemmas\"")'),
      );
      expect(
        read('macos/Runner/GlobalLookupOverlay.swift'),
        contains('"popupLemmas",'),
      );
      expect(
        read('linux/lookup_card/card_overlay.cc'),
        contains('"popupLemmas",'),
      );
      for (final String root in <String>[
        '../tools/browser-extension',
        'assets/browser_extension',
      ]) {
        expect(read('$root/bridge-shim.js'), contains("case 'popupLemmas':"));
        expect(read('$root/side-panel.js'), contains("'popupLemmas'"));
        expect(read('$root/nested-popup-host.js'), contains("'popupLemmas'"));
        expect(
          read('$root/background.js'),
          contains("fetch(base + '/api/lookup/lemmas'"),
        );
      }
    });

    test('both servers route /api/lookup/lemmas; both hosts implement it', () {
      expect(
        read('lib/src/sync/fushi_api_server.dart'),
        contains("case '/api/lookup/lemmas':"),
      );
      expect(
        read(
          '../packages/fushi_engine/lib/sync/fushi_sync_server/host_routes.part.dart',
        ),
        contains("InterconnectPath.exact('/api/lookup/lemmas')"),
      );
      expect(
        read(
          'lib/src/sync/sync_host_assembly/host_remote_lookup_service.part.dart',
        ),
        contains('FushiRemoteLemmaService'),
      );
      expect(
        read('../packages/fushi_server/lib/src/dictionary_host.dart'),
        contains('FushiRemoteLemmaService'),
      );
    });
  });
}

class _PlainLookup implements FushiRemoteLookupService {
  @override
  Future<LookupOutcome> lookup(LookupQuery query) async =>
      const LookupOutcome();

  @override
  Future<RemoteAudioLookup?> lookupAudio(WordAudioRequest request) async =>
      null;
}

class _LemmaLookup extends _PlainLookup implements FushiRemoteLemmaService {
  int calls = 0;

  @override
  Future<List<List<LemmaToken>>?> lemmaTokens(List<String> texts) async {
    calls++;
    return <List<LemmaToken>>[
      for (final String t in texts)
        t == 'took'
            ? <LemmaToken>[(start: 0, length: 4, lemma: 'take')]
            : <LemmaToken>[],
    ];
  }
}
