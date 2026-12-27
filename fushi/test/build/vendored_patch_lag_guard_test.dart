// tests-for-changes: docs/bugs/*
// tests-for-changes: tool/ffmpeg-unified/patches/ffmpeg/**
// tests-for-changes: tool/ffmpeg-unified/vendored_patch_lag.json
// tests-for-changes: tool/bluray/libbluray/**
// tests-for-changes: tool/vendored_binaries.json
// 守卫：随包产物实际带的补丁 == 配方的补丁 − vendored_patch_lag.json 登记的欠账，逐平台、
// 两个方向都查。
//
// 二进制在别处编、人工 vendor，加了补丁而没重编时，配方看着是修好的、用户手上的包却没修
// （BUG-6483：FFmpeg 补丁 0005）。证据取自产物自己：FFmpeg 移动端 / macOS 是随包的
// GPL 源码声明（source_notice.py 在构建时按补丁目录逐个列名），Windows 与 libbluray 是
// 打包脚本写的来源清单。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:test/test.dart';

import '../helpers/vendored_patch_lag.dart';

Set<String> _patchNames(String dir) => Directory(dir)
    .listSync()
    .whereType<File>()
    .map((File f) => f.uri.pathSegments.last)
    .where((String n) => n.endsWith('.patch'))
    .toSet();

/// 源码声明里 `- patches/ffmpeg/<名>` 的各行。
Set<String> _noticePatches(String notice) {
  const String prefix = '- patches/ffmpeg/';
  return <String>{
    for (final String line in const LineSplitter().convert(notice))
      if (line.trim() case final String entry
          when entry.startsWith(prefix) && entry.endsWith('.patch'))
        entry.substring(prefix.length),
  };
}

Object? _json(String path) => jsonDecode(File(path).readAsStringSync());

/// Windows 来源清单里 [name] 一项登记的补丁；没有该项 = 用的是未打补丁的上游包。
Set<String> _windowsPatches(String name) {
  final Iterable<Map<String, dynamic>> hits =
      (_json(
                '../third_party/media_kit_libs_windows_video/'
                'native-dependency-packages.json',
              )
              as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .where((Map<String, dynamic> p) => p['name'] == name);
  if (hits.isEmpty) return <String>{};
  return (hits.single['patches'] as Map<String, dynamic>).keys.toSet();
}

void _expectLag(
  String recipe,
  String platform,
  Set<String> recipePatches,
  Set<String> shipped,
) {
  expect(
    shipped.difference(recipePatches),
    isEmpty,
    reason: '$platform 的随包 $recipe 带着配方里已经没有的补丁——产物要重编',
  );
  expect(
    recipePatches.difference(shipped),
    laggingPatches(recipe, platform),
    reason:
        '$platform 的随包 $recipe 缺的补丁与 vendored_patch_lag.json 不一致：'
        '新补丁没重编就登记进去；产物已重新 vendor 就把条目删掉',
  );
}

void main() {
  group('FFmpeg（tool/ffmpeg-unified/patches/ffmpeg）', () {
    final Set<String> recipe = _patchNames(
      '../tool/ffmpeg-unified/patches/ffmpeg',
    );

    test('Android AAR', () {
      final Archive aar = ZipDecoder().decodeBytes(
        File(
          '../third_party/ffmpeg_kit_next_flutter/android/libs/'
          'ffmpeg-kit-next.aar',
        ).readAsBytesSync(),
      );
      final String notice = utf8.decode(
        aar.findFile('res/raw/source.txt')!.content as List<int>,
      );
      _expectLag('ffmpeg', 'android', recipe, _noticePatches(notice));
    });

    test('iOS xcframework（两个切片）', () {
      for (final String slice in <String>[
        'ios-arm64',
        'ios-arm64_x86_64-simulator',
      ]) {
        final String notice = File(
          '../third_party/ffmpeg_kit_next_flutter/ios/ffmpeg_kit_next_flutter/'
          'Frameworks/ffmpegkit.xcframework/$slice/ffmpegkit.framework/SOURCE',
        ).readAsStringSync();
        _expectLag('ffmpeg', 'ios', recipe, _noticePatches(notice));
      }
    });

    test('macOS 布局包', () {
      final Archive layout = TarDecoder().decodeBytes(
        GZipDecoder().decodeBytes(
          File(
            '../third_party/media_kit_libs_macos_video/native/'
            'ffmpeg-unified-macos.tar.gz',
          ).readAsBytesSync(),
        ),
      );
      final String notice = utf8.decode(
        layout
                .findFile(
                  'Frameworks/libavformat.framework/Versions/A/Resources/SOURCE',
                )!
                .content
            as List<int>,
      );
      _expectLag('ffmpeg', 'macos', recipe, _noticePatches(notice));
    });

    test('Windows 运行时', () {
      _expectLag(
        'ffmpeg',
        'windows',
        recipe,
        _windowsPatches('fushi-unified-ffmpeg'),
      );
    });
  });

  group('libbluray（tool/bluray/libbluray/patches）', () {
    final Set<String> recipe = _patchNames('../tool/bluray/libbluray/patches');

    test('Windows 运行时', () {
      _expectLag(
        'libbluray',
        'windows',
        recipe,
        _windowsPatches('fushi-libbluray'),
      );
    });

    test('Android libmpv', () {
      final Map<String, dynamic> provenance =
          _json(
                '../third_party/media_kit_libs_android_video/android/native/'
                'bluray-menu-v1/provenance.json',
              )
              as Map<String, dynamic>;
      _expectLag(
        'libbluray',
        'android',
        recipe,
        (provenance['patches'] as Map<String, dynamic>).keys
            .where((String k) => k.startsWith('libbluray-patches/'))
            .map((String k) => k.split('/').last)
            .toSet(),
      );
    });
  });

  test('欠账没清完，对应的 bug 不能标成已修复；欠账清完，登记也要删', () {
    final Map<String, dynamic> lag = vendoredPatchLag();
    final Set<String> listed = <String>{
      for (final String recipe in <String>['ffmpeg', 'libbluray'])
        for (final dynamic patches
            in (lag[recipe] as Map<String, dynamic>).values)
          ...(patches as List<dynamic>).cast<String>(),
    };
    final Map<String, String> bugs = (lag['openBugs'] as Map<String, dynamic>)
        .cast<String, String>();
    expect(bugs.keys.toSet(), listed);
    for (final String slug in bugs.values.toSet()) {
      // 按 slug 找：合并时 settle 可能改号，不改 slug。
      final List<File> files = Directory('../docs/bugs')
          .listSync()
          .whereType<File>()
          .where((File f) => f.path.endsWith('-$slug.md'))
          .toList();
      expect(files, hasLength(1), reason: slug);
      expect(
        files.single.readAsStringSync(),
        contains('- **[ ] ①'),
        reason: '$slug：随包产物还没带上补丁，用户手上没修好',
      );
    }
  });
}
