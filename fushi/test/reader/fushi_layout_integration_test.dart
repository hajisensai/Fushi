import 'dart:convert';
import 'dart:io';
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi/src/reader/reader_settings.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_layout/fushi_layout.dart';
import 'package:fushi_layout/preview_transport.dart';
import 'package:fushi_layout/session.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_html_builder.dart';
import 'package:fushi/src/reader/fushi_layout_runtime.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/app_prefs_host_context.dart';

void main() {
  test(
    'Restore exact study-unit positions first, then normalized progress',
    () {
      expect(const FlSavedPosition(37, .8).unitIn(100), 37);
      expect(const FlSavedPosition(-1, .8).unitIn(100), 80);
      expect(const FlSavedPosition(100, .75).unitIn(80), 60);
      expect(const FlSavedPosition(-1, 1).unitIn(100), 99);
      expect(const FlSavedPosition(37, 1).unitIn(0), 0);
      expect(const FlSavedPosition(-1, double.nan).atStart, isTrue);
    },
  );
  test(
    'Layout trials are independent opt-ins and unknown engines use WebView',
    () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
        hostContext: appPrefsTestHostContext(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      expect(settings.readerRenderEngine, 'webview');
      expect(settings.popupRenderEngine, 'webview');
      await settings.setReaderRenderEngine('fushi_layout');
      expect(settings.readerRenderEngine, 'fushi_layout');
      expect(settings.popupRenderEngine, 'webview');
      await settings.setPopupRenderEngine('fushi_layout');
      await settings.setReaderRenderEngine('unknown');
      expect(settings.readerRenderEngine, 'webview');
      expect(settings.popupRenderEngine, 'fushi_layout');
      await settings.setPopupRenderEngine('unknown');
      expect(settings.popupRenderEngine, 'webview');
    },
  );
  test('Missing host disables layout', () {
    FushiLayoutRuntime.setExecutableOverrideForTest('');
    addTearDown(() => FushiLayoutRuntime.setExecutableOverrideForTest(null));
    expect(FushiLayoutRuntime.isAvailable, isFalse);
  });
  group('FushiLayoutRuntime', () {
    test('countHtmlStudyUnitsPerTextNode aligns with fl_host Index::new', () {
      const String html = '''<!doctype html><html><body>
        <p>山路<ruby>を<rt>ふりがな</rt></ruby>登りながら。</p>
        <p><em>H</em>ello world don’t stop!</p>
        <div data-fushi-chrome="1">ignored chrome text</div>
        <style>.x { color: red; }</style>
      </body></html>''';
      expect(FushiLayoutRuntime.countHtmlStudyUnitsPerTextNode(html), 13);
    });

    test('detectTextDefaultLang recognizes multilingual scripts', () {
      expect(FushiLayoutRuntime.detectTextDefaultLang('鏡が池'), 'ja');
      expect(FushiLayoutRuntime.detectTextDefaultLang('やまみち'), 'ja');
      expect(FushiLayoutRuntime.detectTextDefaultLang('안녕하세요'), 'ko');
      expect(FushiLayoutRuntime.detectTextDefaultLang('شهر تمانية'), 'ar');
      expect(FushiLayoutRuntime.detectTextDefaultLang('שלום עולם'), 'he');
      expect(FushiLayoutRuntime.detectTextDefaultLang('आदि पर्व'), 'hi');
      expect(FushiLayoutRuntime.detectTextDefaultLang('ภาษาไทย'), 'th');
      expect(FushiLayoutRuntime.detectTextDefaultLang('hello world'), 'en');
    });

    test('mapFushiTheme maps dark/light presets consistently', () {
      expect(FushiLayoutRuntime.mapFushiTheme('dark-theme'), 'dark');
      expect(FushiLayoutRuntime.mapFushiTheme('black-theme'), 'dark');
      expect(FushiLayoutRuntime.mapFushiTheme('light-theme'), 'light');
      expect(FushiLayoutRuntime.mapFushiTheme('sepia-theme'), 'light');
    });
  });

  group('DictionaryPopupHtmlBuilder', () {
    test('renders Yomitan JSON and MDX HTML with rewritten MDD asset keys', () {
      final DictionarySearchResult result = DictionarySearchResult(
        searchTerm: '食べる',
        entries: <DictionaryEntry>[
          DictionaryEntry(
            dictionaryName: '大辞林',
            word: '食べる',
            reading: 'たべる',
            meaning: jsonEncode(<String, dynamic>{
              'type': 'structured-content',
              'content': <dynamic>[
                <String, dynamic>{
                  'tag': 'ul',
                  'content': <dynamic>[
                    <String, dynamic>{'tag': 'li', 'content': '口に入れて噛み、飲み込む。'},
                  ],
                },
                <String, dynamic>{
                  'type': 'image',
                  'path': 'img/eat.png',
                  'alt': 'eat',
                },
              ],
            }),
          ),
          DictionaryEntry(
            dictionaryName: 'Oxford MDX',
            word: 'eat',
            reading: 'iːt',
            meaning:
                '<div class="def"><img src="dictmedia://pics/apple.jpg"><a href="sound://eat.mp3">🔊</a><a href="entry://food">food</a></div>',
          ),
        ],
      );

      final String html = DictionaryPopupHtmlBuilder.build(
        result: result,
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        fontSizePx: 15,
        dictionaryStyles: const <String, String>{
          'Oxford MDX': '.def { font-size: 14px; }',
        },
        defaultLang: 'ja',
      );

      expect(html, contains('<!doctype html>'));
      expect(html, contains('lang="ja"'));
      expect(html, contains('食べる'));
      expect(html, contains('たべる'));
      expect(html, contains('口に入れて噛み、飲み込む。'));
      expect(
        html,
        contains('src="dict/${Uri.encodeComponent('大辞林')}/img/eat.png"'),
      );
      expect(
        html,
        contains(
          'src="dict/${Uri.encodeComponent('Oxford MDX')}/pics/apple.jpg"',
        ),
      );
      expect(html, contains('href="sound://eat.mp3"'));
      expect(html, contains('href="entry://food"'));
      expect(html, contains('.def { font-size: 14px; }'));

      final ({String dictName, String assetPath})? parsed =
          DictionaryPopupHtmlBuilder.parseDictAssetKey(
            'dict/${Uri.encodeComponent('Oxford MDX')}/pics/apple.jpg',
          );
      expect(parsed, isNotNull);
      expect(parsed!.dictName, 'Oxford MDX');
      expect(parsed.assetPath, 'pics/apple.jpg');
    });
  });

  group('Fushi bundled fl_view_host smoke', () {
    // Flutter 测试程序位于 SDK 目录。联测时只给此用例指定已构建的宿主，应用本身仍只找随包程序。
    const String testHost = String.fromEnvironment('FUSHI_TEST_LAYOUT_HOST');
    test(
      'renders multilingual dictionary HTML end-to-end when host exists',
      () async {
        if (testHost.isNotEmpty) {
          expect(File(testHost).isAbsolute, isTrue);
          FushiLayoutRuntime.setExecutableOverrideForTest(testHost);
          addTearDown(
            () => FushiLayoutRuntime.setExecutableOverrideForTest(null),
          );
        }
        final String? exe = FushiLayoutRuntime.resolveHostExecutable();
        expect(exe, isNotNull);
        expect(File(exe!).existsSync(), isTrue);
        final PreviewTransport transport = await PreviewTransport.start(
          executable: exe,
          read: (String kind, String key, int limit) async => null,
          interactive: true,
        );
        final FlSession session = FlSession(transport);
        try {
          final String html = DictionaryPopupHtmlBuilder.build(
            result: DictionarySearchResult(
              searchTerm: 'šahr',
              entries: <DictionaryEntry>[
                DictionaryEntry(
                  dictionaryName: 'Multilingual Test',
                  word: 'شهر',
                  reading: 'šahr',
                  meaning: '<p>month · 月（つき）· <ruby>山路<rt>やまみち</rt></ruby></p>',
                ),
              ],
            ),
            colorScheme: const ColorScheme.light(),
            fontSizePx: 16,
            defaultLang: 'ja',
          );
          final ({FlRaster page, FlDiagnostics diagnostics}) loaded =
              await session.loadResilient(
                html,
                const FlSettings(
                  size: Size(360, 420),
                  dpr: 1,
                  fontSize: 16,
                  defaultLang: 'ja',
                  hangingPunctuation: true,
                  harmonizeFonts: true,
                ),
                scripts: true,
              );
          expect(loaded.page.size, const Size(360, 420));
          expect(loaded.page.image.width, 360);
          expect(loaded.page.image.height, 420);
          expect(loaded.diagnostics.staticFallback, isFalse);
          loaded.page.image.dispose();
        } finally {
          await session.close();
        }
      },
      skip: testHost.isNotEmpty || FushiLayoutRuntime.isAvailable
          ? false
          : 'Requires the desktop layout host next to the test executable.',
    );
  });
}
