import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_platform/fushi_channels.dart';

/// 拍板台 design-ass-missing-font-fallback / design-ass-font-fallback-mac-linux：
/// 有 mpv 的三个桌面端都由原生侧照 libass **本平台字体提供者**的 `get_fallback`
/// 回答 `resolveFallbackFaces`，三份实现共用同一条契约、同一套 libass 选面式。
///
/// 原生代码只有 Windows 能在本机编译跑（runner 的 C++ 闸门测试）；macOS / Linux
/// 只在各自的构建里编译，这里钉住三份源码里不能漂的东西：查询原语就是 libass
/// 用的那个、契约字段名逐字一致、`font_attributes_similarity` 的系数一致。
const Map<String, String> _impls = <String, String>{
  'windows': 'windows/runner/subtitle_font_fallback.cpp',
  'macos': 'macos/Runner/FushiSubtitleFontFallback.swift',
  'linux': 'linux/runner/subtitle_font_fallback.cc',
};

/// C++ 两端的实现头（经它们 include 共用的选面头）。
const Map<String, String> _headers = <String, String>{
  'windows': 'windows/runner/subtitle_font_fallback.h',
  'linux': 'linux/runner/subtitle_font_fallback.h',
};

/// Windows 与 Linux 共用的 libass 族内选面头。
const String _sharedMatch = 'windows/runner/subtitle_libass_match.h';

const Map<String, String> _channels = <String, String>{
  'windows': 'windows/runner/subtitle_font_fallback_channel.cpp',
  'macos': 'macos/Runner/FushiSubtitleFontFallback.swift',
  'linux': 'linux/runner/subtitle_font_fallback_channel.cc',
};

/// libass 各提供者 get_fallback 的查询原语。
const Map<String, List<String>> _primitives = <String, List<String>>{
  'windows': <String>['CreateTextLayout(', 'L"Arial"', 'HasCharacter('],
  'macos': <String>[
    'CTFontCreateWithName(',
    'CTFontCreateForString(',
    'UTF32LE',
    'CTFontCopyFamilyName(',
  ],
  'linux': <String>[
    'FcFontSort(',
    '"sans-serif"',
    'FcPatternDel(pattern, FC_LANG)',
    'FcCharSetHasChar(',
    'FcInitLoadConfigAndFonts(',
  ],
};

String _read(String path) => File(path).readAsStringSync();

void main() {
  test('channel is declared for exactly the three mpv desktop platforms', () {
    expect(FushiChannels.subtitleFontFallback.platforms, <FushiChannelPlatform>{
      FushiChannelPlatform.windows,
      FushiChannelPlatform.macos,
      FushiChannelPlatform.linux,
    });
  });

  for (final String platform in _impls.keys) {
    test('$platform replays libass get_fallback with its own provider', () {
      final String source = _read(_impls[platform]!);
      for (final String primitive in _primitives[platform]!) {
        expect(source, contains(primitive), reason: '$platform: $primitive');
      }
      // libass font_attributes_similarity：斜体罚 1 / 4，合成加粗阈值 150、
      // 偏移 120，字重距离 73/256。Windows / Linux 共用一份 C++ 头，macOS 是
      // Swift 逐字同式。
      final String similarity = platform == 'macos'
          ? source
          : _read(_sharedMatch);
      final String? header = _headers[platform];
      if (header != null) {
        expect(
          _read(header),
          contains('subtitle_libass_match.h'),
          reason: platform,
        );
      }
      for (final String term in <String>['150', '120', '73 *', '/ 256']) {
        expect(
          similarity,
          contains(term),
          reason: '$platform similarity: $term',
        );
      }
    });

    test('$platform answers the shared payload shape', () {
      final String source = _read(_channels[platform]!);
      for (final String key in <String>[
        '"faces"',
        '"faceIndexes"',
        '"family"',
        '"win32Family"',
        '"regularWeight"',
        '"boldWeight"',
      ]) {
        expect(source, contains(key), reason: '$platform: $key');
      }
    });
  }

  test('runners register the channel and build the gate tests', () {
    expect(
      _read('macos/Runner/AppDelegate.swift'),
      contains('FushiSubtitleFontFallback.register('),
    );
    expect(
      _read('macos/Runner.xcodeproj/project.pbxproj'),
      contains('FushiSubtitleFontFallback.swift in Sources'),
    );
    expect(
      _read('linux/runner/my_application.cc'),
      contains('fushi_subtitle_font_fallback_channel_new(messenger)'),
    );
    final String linuxCmake = _read('linux/runner/CMakeLists.txt');
    expect(linuxCmake, contains('"subtitle_font_fallback_channel.cc"'));
    expect(
      linuxCmake,
      contains(
        'add_dependencies(\${BINARY_NAME} '
        'fushi_linux_subtitle_font_fallback_gate)',
      ),
    );
  });
}
