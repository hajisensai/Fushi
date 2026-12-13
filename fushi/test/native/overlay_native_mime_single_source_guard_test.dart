// 守卫（拍板 review-overlay-mime-single-source）：应用外查词浮窗的 Content-Type
// 只有一个来源——Dart（fushi/lib/src/lookup/overlay_resource_reply.dart）。
//
// 以前 Windows / Linux / macOS 浮窗各自按 URL 扩展名另猜一份类型（三张扩展名表，
// 与 app 内 WebView 的 DictionaryMediaRequest.contentType 各自漂移）。现在词典媒体与
// 词条取回的类型随字节经 getMedia 回包下发，弹窗静态资源的类型清单随 prepare 下发；
// 原生只照单使用。本守卫让「原生浮窗源码里再写一张扩展名 → MIME 表」写不出来：
// 这些文件里除 404 用的 text/plain 外不许出现任何 MIME 字面量，也不许按扩展名取值。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/overlay_resource_reply.dart';

/// 浮窗原生宿主的全部源码（伺服 / 转发浮窗资源的每一处）。
const List<String> kOverlayNativeSources = <String>[
  'windows/runner/global_lookup_window.cpp',
  'windows/runner/global_lookup_window.h',
  'windows/runner/flutter_window.cpp',
  'linux/lookup_card/card_overlay.cc',
  'linux/lookup_card/card_overlay.h',
  'linux/lookup_card/main.cc',
  'linux/runner/global_lookup_channel.cc',
  'macos/Runner/GlobalLookupOverlay.swift',
];

/// 引号里的 MIME 字面量（`"image/png"`、`L"Content-Type: text/css"` 之类）。
final RegExp _mimeLiteral = RegExp(
  r'''["'][^"'\n]*\b(?:text|image|audio|video|font|application)/[a-z0-9.+-]+''',
  caseSensitive: false,
);

/// 允许的唯一 MIME 字面量：没有资源时 404 回包用的类型。
final RegExp _allowed = RegExp(r'\btext/plain\b');

/// 按扩展名取值的写法。
final List<RegExp> _extensionLookups = <RegExp>[
  RegExp(r'pathExtension'),
  RegExp(
    r'find_last_of\(\s*'
    "'"
    r'\.'
    "'"
    r'\s*\)',
  ),
  RegExp(r'\bLowerExtension\b'),
  RegExp(r'contentType\(\s*for'),
];

String _stripComments(String src) => src
    .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '')
    .split('\n')
    .map((String line) {
      final int i = line.indexOf('//');
      // `//` 在字符串里（如 "image://"）时不是注释：只剥前面引号已配平的。
      if (i < 0) return line;
      final String head = line.substring(0, i);
      return '"'.allMatches(head).length.isEven ? head : line;
    })
    .join('\n');

void main() {
  group('浮窗原生源码不再按扩展名猜 Content-Type', () {
    for (final String path in kOverlayNativeSources) {
      test(path, () {
        final String code = _stripComments(File(path).readAsStringSync());
        final List<String> offending = <String>[
          for (final Match m in _mimeLiteral.allMatches(code))
            if (!_allowed.hasMatch(m.group(0)!)) m.group(0)!,
        ];
        expect(
          offending,
          isEmpty,
          reason:
              '$path 里出现了 MIME 字面量；Content-Type 只能来自 Dart 的 '
              'OverlayResourceReply / popupAssetContentTypes',
        );
        for (final RegExp lookup in _extensionLookups) {
          expect(
            lookup.hasMatch(code),
            isFalse,
            reason: '$path 按扩展名取类型（${lookup.pattern}）',
          );
        }
      });
    }
  });

  group('三端都读 Dart 下发的类型', () {
    test('getMedia 回包的 contentType 键三端都读', () {
      expect(kOverlayReplyContentTypeKey, 'contentType');
      expect(kOverlayReplyDataKey, 'data');
      final String win = File(
        'windows/runner/flutter_window.cpp',
      ).readAsStringSync();
      expect(win, contains('flutter::EncodableValue("contentType")'));
      expect(win, contains('flutter::EncodableValue("data")'));
      final String linuxRunner = File(
        'linux/runner/global_lookup_channel.cc',
      ).readAsStringSync();
      expect(linuxRunner, contains('fl_value_lookup_string(result, "data")'));
      expect(
        linuxRunner,
        contains('fl_value_lookup_string(result, "contentType")'),
      );
      final String linuxCard = File(
        'linux/lookup_card/main.cc',
      ).readAsStringSync();
      expect(
        linuxCard,
        contains('json_object_get_string_member(message, "contentType")'),
      );
      final String mac = File(
        'macos/Runner/GlobalLookupOverlay.swift',
      ).readAsStringSync();
      expect(mac, contains('map["data"] as? FlutterStandardTypedData'));
      expect(mac, contains('map["contentType"] as? String'));
    });

    test('Linux / macOS 的弹窗静态资源按 prepare 下发的清单取类型', () {
      expect(kOverlayAssetContentTypesKey, 'assetContentTypes');
      expect(
        File('linux/lookup_card/card_overlay.cc').readAsStringSync(),
        contains('Member(args, "assetContentTypes")'),
      );
      expect(
        File('macos/Runner/GlobalLookupOverlay.swift').readAsStringSync(),
        contains('args["assetContentTypes"] as? [String: String]'),
      );
    });

    test('两个 Windows 浮窗实例共用同一个解析器', () {
      final String win = File(
        'windows/runner/flutter_window.cpp',
      ).readAsStringSync();
      expect(
        'SetMediaResolver(MakeGlobalLookupMediaResolver())'
            .allMatches(win)
            .length,
        2,
      );
      expect('InvokeMethod("getMedia"'.allMatches(win).length, 1);
    });
  });
}
