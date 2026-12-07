// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/*
// tests-for-changes: packages/*/lib/**

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 词典媒体 URL（`image://` / `dictmedia://`）只能经 fushi_engine 的
/// `parseDictionaryMediaUrl` 解析，取到的字节只能经 `DictionaryMediaRequest.finish`
/// 交给页面（拍板台 design-popup-svg-mono-tint）。
///
/// 以前 app 内 WebView（本机 / 远端结果）、桌面查词浮窗、查词音频各自手写一份
/// `scheme == 'image'` + `queryParameters['dictionary' / 'path']` 解析；给 URL 加一个参数（单色 SVG 的
/// `ink=`）就得四处同改，漏一处就是一个取图面不生效。这里把「别处再手写一份」判红。
void main() {
  const String singleParser =
      '../packages/fushi_engine/lib/dictionary/dictionary_media_types.dart';

  List<File> dartSources() =>
      <Directory>[
            Directory('lib'),
            ...Directory('../packages')
                .listSync()
                .whereType<Directory>()
                .map((Directory d) => Directory('${d.path}/lib'))
                .where((Directory d) => d.existsSync()),
          ]
          .expand(
            (Directory d) => d
                .listSync(recursive: true)
                .whereType<File>()
                .where((File f) => f.path.endsWith('.dart')),
          )
          .toList();

  test('no hand-written image:// / dictmedia:// parser outside the engine', () {
    final RegExp handParse = RegExp(
      r'''scheme\s*[!=]=\s*'(image|dictmedia)'|'''
      r'''queryParameters\[\s*'dictionary'\s*\]''',
    );
    final List<String> offenders = <String>[];
    for (final File f in dartSources()) {
      final String norm = f.path.replaceAll(r'\', '/');
      if (norm.endsWith(singleParser.substring(2))) continue;
      // 浏览器扩展的 HTTP 端点 `GET /api/media/dictionary?dictionary=&path=&ink=`
      // 是另一种 URL 形状（同一个 inkDictionaryMedia 出口）。
      if (norm.endsWith('fushi_sync_server/lookup.part.dart')) continue;
      final List<String> lines = const LineSplitter().convert(
        maskComments(f.readAsStringSync()),
      );
      for (int i = 0; i < lines.length; i++) {
        final String line = lines[i].trimLeft();
        if (handParse.hasMatch(line)) offenders.add('$norm:${i + 1}: $line');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '词典媒体 URL 一律用 parseDictionaryMediaUrl 解析、'
          'DictionaryMediaRequest.finish 出字节',
    );
  });

  test('the shared parser carries the ink parameter to the finish exit', () {
    final String src = File(singleParser).readAsStringSync();
    expect(src, contains('DictionaryMediaRequest? parseDictionaryMediaUrl('));
    expect(src, contains('queryParameters[kDictionaryMediaInkParam]'));
    expect(src, contains('inkDictionaryMedia(bytes, path, ink)'));
  });
}
