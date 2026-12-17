import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_resource_source.dart';
import 'package:fushi/src/pages/implementations/dictionary_webview_media.dart';
import 'package:fushi_engine/dictionary/word_audio_request.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart' show LemmaToken;

/// 远端资源源的替身：按 (词典, 路径) 回固定字节，记下被问过什么。
class _Files implements DictionaryPopupResourceSource {
  _Files(this.files);

  final Map<String, DictionaryPopupMedia> files;
  final List<String> asked = <String>[];

  @override
  Map<String, String> get dictionaryStyles => const <String, String>{};

  @override
  Future<DictionaryPopupMedia?> mediaFile(String d, String p) async {
    asked.add('$d|$p');
    return files['$d|$p'];
  }

  @override
  Future<String?> wordAudioRef(WordAudioRequest request) async => null;

  @override
  Future<List<List<LemmaToken>>?> lemmaTokens(List<String> texts) async => null;
}

DictionaryPopupMedia _media(String text, String type) => DictionaryPopupMedia(
  bytes: Uint8List.fromList(utf8.encode(text)),
  contentType: type,
);

void main() {
  group('dictionaryMediaWebResourceResponse', () {
    test(
      'returns 404 for malformed image scheme before dictionary init',
      () async {
        final response = await dictionaryMediaWebResourceResponse(
          Uri.parse('image://?dictionary=Dict'),
        );

        expect(response, isNotNull);
        expect(response!.statusCode, 404);
        expect(response.contentType, 'text/plain');
        expect(response.data, isEmpty);
      },
    );

    test(
      'returns 404 for malformed dictmedia scheme before dictionary init',
      () async {
        final response = await dictionaryMediaWebResourceResponse(
          Uri.parse('dictmedia://styles.css'),
        );

        expect(response, isNotNull);
        expect(response!.statusCode, 404);
        expect(response.contentType, 'text/plain');
        expect(response.data, isEmpty);
      },
    );
  });

  group('dictionaryMediaCustomSchemeResponse', () {
    test('handles malformed image scheme before dictionary init', () async {
      final response = await dictionaryMediaCustomSchemeResponse(
        Uri.parse('image://?dictionary=Dict'),
      );

      expect(response, isNotNull);
      expect(response!.contentType, 'text/plain');
      expect(response.contentEncoding, 'utf-8');
      expect(response.data, isEmpty);
    });

    test('handles malformed dictmedia scheme before dictionary init', () async {
      final response = await dictionaryMediaCustomSchemeResponse(
        Uri.parse('dictmedia://styles.css'),
      );

      expect(response, isNotNull);
      expect(response!.contentType, 'text/plain');
      expect(response.contentEncoding, 'utf-8');
      expect(response.data, isEmpty);
    });
  });

  // BUG-6132：沙箱 srcdoc 内联媒体走 getDictAsset 的 url 请求，字节与 WebView 拦截同一个出口。
  group('dictAssetBridgeReply', () {
    const String monoSvg =
        '<svg xmlns="http://www.w3.org/2000/svg"><path fill="#000" d="M0 0h1v1z"/></svg>';
    final _Files files = _Files(<String, DictionaryPopupMedia>{
      'D|css/s.css': _media('.a{color:red}', 'application/octet-stream'),
      'D|img/a.svg': _media(monoSvg, 'image/svg+xml'),
      'D|img/big.png': DictionaryPopupMedia(
        bytes: Uint8List(2048),
        contentType: 'image/png',
      ),
      'D|js/x.js': _media('window.x = 1;', 'text/javascript'),
    });

    test('dictmedia:// stylesheet comes back as text/css base64', () async {
      final Object? reply = await dictAssetBridgeReply(<String, Object?>{
        'url': 'dictmedia://css%2Fs.css?dictionary=D',
      }, resources: files);
      expect(reply, <String, Object?>{
        'mime': 'text/css',
        'data': base64Encode(utf8.encode('.a{color:red}')),
      });
    });

    test('image:// svg goes through the same ink exit', () async {
      final Map<String, Object?> reply =
          await dictAssetBridgeReply(<String, Object?>{
                'url': 'image://?dictionary=D&path=img%2Fa.svg&ink=ff0000',
              }, resources: files)
              as Map<String, Object?>;
      final String svg = utf8.decode(base64Decode(reply['data']! as String));
      expect(svg, contains('ff0000'));
      expect(svg, isNot(contains('#000')));
    });

    test('over the requested cap answers tooLarge without the bytes', () async {
      expect(
        await dictAssetBridgeReply(<String, Object?>{
          'url': 'image://?dictionary=D&path=img%2Fbig.png',
          'maxBytes': 1024,
        }, resources: files),
        <String, Object?>{'tooLarge': true, 'size': 2048},
      );
    });

    test('non-media urls, missing files and bad args answer null', () async {
      expect(
        await dictAssetBridgeReply(<String, Object?>{
          'url': 'https://example.com/a.png',
        }, resources: files),
        isNull,
      );
      expect(
        await dictAssetBridgeReply(<String, Object?>{
          'url': 'image://?dictionary=D&path=missing.png',
        }, resources: files),
        isNull,
      );
      expect(await dictAssetBridgeReply('x', resources: files), isNull);
    });

    test('script mode still returns .js source only', () async {
      expect(
        await dictAssetBridgeReply(<String, Object?>{
          'dictionary': 'D',
          'path': 'js/x.js',
        }, resources: files),
        'window.x = 1;',
      );
      expect(
        await dictAssetBridgeReply(<String, Object?>{
          'dictionary': 'D',
          'path': 'css/s.css',
        }, resources: files),
        isNull,
      );
    });
  });
}
