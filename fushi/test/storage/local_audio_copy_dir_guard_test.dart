// tests-for-changes: fushi/lib/**
// tests-for-changes: fushi/tool/**
// tests-for-changes: packages/fushi_core/lib/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_server/lib/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';
import '../helpers/storage_derivation_scan.dart';

/// 第 3 批 D2-app 守卫：本地发音库副本（`local_audio_<n>.db` 及旁文件）的名字与落点各只有一处
/// 声明。
///
/// 起因（D2-app 审查）：v183 宿主步骤把副本从 support 顶层收进库目录
/// （`EngineStorageArea.localAudioLibraries`）后，备份的打包 / 预览计数 / 恢复三处仍各自列
/// support 顶层，于是备份包里一个副本都没有。这类问题能出现，是因为「副本叫什么」和「副本在哪个
/// 目录」散在各处手写。收口后：
///  1. 副本名的正则只在引擎 `local_audio_library_store.dart` 声明
///     （`kLocalAudioCopyDbName` / `kLocalAudioCopyFileName`），别处不许再手写；
///  2. 按副本名列目录的文件，目录必须从库目录登记项派生（文件里出现 `localAudioLibraries`）——
///     只认 support 顶层的旧枚举写不出来。
void main() {
  const List<String> scanRoots = <String>[
    'lib',
    'tool',
    '../packages/fushi_engine/lib',
    '../packages/fushi_server/lib',
    '../packages/fushi_core/lib',
  ];
  const String owner =
      'packages/fushi_engine/lib/sync/local_audio_library_store.dart';

  late final List<SourceFile> sources = <SourceFile>[
    for (final String corpusRoot in scanRoots) ...dartSourcesUnder(corpusRoot),
  ];

  test('扫描规模哨兵（cwd = fushi/）', () {
    expectScanScale(
      sources.length,
      what:
          'fushi/lib + fushi/tool + fushi_engine / fushi_server / fushi_core 的 lib',
      atLeast: 3800,
      measured: 4751,
    );
  });

  test('副本名的正则只在引擎声明一处', () {
    final RegExp literal = RegExp(r'local_audio_\\{1,2}d');
    final List<String> hits = <String>[
      for (final SourceFile f in sources)
        if (!f.path.endsWith(owner) && literal.hasMatch(f.masked)) f.path,
    ];
    expect(
      hits,
      isEmpty,
      reason:
          '副本名用 kLocalAudioCopyDbName / kLocalAudioCopyFileName（$owner），'
          '不手写正则',
    );
  });

  test('按副本名列目录的文件从库目录登记项派生目录', () {
    final RegExp copyName = RegExp(r'\bkLocalAudioCopy(?:DbName|FileName)\b');
    final RegExp listing = RegExp(r'\.list(?:Sync)?\(');
    final List<String> listers = <String>[];
    final List<String> hits = <String>[];
    for (final SourceFile f in sources) {
      final String code = f.masked;
      if (!copyName.hasMatch(code) || !listing.hasMatch(code)) continue;
      listers.add(f.path);
      if (!code.contains('localAudioLibraries')) hits.add(f.path);
    }
    expect(listers, isNotEmpty, reason: '判据失效：至少备份打包 / 布局步骤会按副本名列目录');
    expect(
      hits,
      isEmpty,
      reason:
          '列副本的目录取 EngineStorageArea.localAudioLibraries'
          '（app / 引擎）或 ServerPaths.localAudioLibraries（服务端）',
    );
  });
}
