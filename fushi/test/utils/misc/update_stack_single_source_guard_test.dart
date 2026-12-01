import 'dart:io';

import 'package:test/test.dart';

/// 自更新栈合一（架构重构 Q1 / update-stack-fork）的结构守卫。
///
/// 收口之后每类事实只有一份实现，这里守住「别再长出第二份」：
///
/// * release 模型（tag / 版本比较、通道准入、digest 规范化）只在
///   `packages/fushi_engine/lib/updates/release_model.dart` 与
///   `packages/fushi_engine/lib/utils/misc/sha256_digest.dart`；app 的更新代码与
///   `fushi_server` 的自更新不得再自写判据。
/// * 下载只有一个引擎（`fushi_engine` 的 ResumableDownloader / SegmentedDownloader /
///   DownloadPlan）；app 与服务端不得再自写分片规划或手搓流式落盘。
/// * 传输层 `update_transfer.dart` 不 import 任何 UI 包。
/// * 平台只在 `updaterForCurrentPlatform` 选一次：门面 / 对话框 / 无头入口不写
///   `Platform.isX`，差异走 `PlatformUpdater` 的方法。
void main() {
  List<File> dartFilesUnder(String dir) => Directory(dir)
      .listSync(recursive: true)
      .whereType<File>()
      .where((File f) => f.path.endsWith('.dart'))
      .toList();

  final List<File> appUpdateFiles = <File>[
    ...Directory('lib/src/utils/misc').listSync().whereType<File>().where(
      (File f) =>
          RegExp(r'[\\/]update_[^\\/]*\.dart$').hasMatch(f.path) ||
          f.path.endsWith('platform_updater.dart') ||
          f.path.endsWith('flatpak_updater.dart') ||
          f.path.endsWith('mac_update_handoff.dart'),
    ),
    ...dartFilesUnder('lib/src/utils/misc/updaters'),
    ...dartFilesUnder('lib/src/updates'),
  ];
  final List<File> serverUpdateFiles = dartFilesUnder(
    '../packages/fushi_server/lib/src/self_update',
  );

  /// 去掉 `//` 注释后的源码：文档里可以提旧做法，代码里不行。
  String code(File f) => f
      .readAsLinesSync()
      .map((String l) {
        final int at = l.indexOf('//');
        return at < 0 ? l : l.substring(0, at);
      })
      .join('\n');

  test('fixture sanity: the scanned sets are not empty', () {
    expect(appUpdateFiles.length, greaterThan(10));
    expect(serverUpdateFiles, isNotEmpty);
  });

  test(
    'release digests / channels / version order come from the release model',
    () {
      final Map<String, Pattern> forbidden = <String, Pattern>{
        'sha256: prefix parsing (use normalizeSha256Digest)': "'sha256:'",
        'hand-written sha256 hex regex (use isSha256Hex)': '[0-9a-f]{64}',
        'draft flag check (use releaseTrackOf / isAppVersionRelease)':
            "['draft']",
        'prerelease channel check (use releaseTrackOf)': RegExp(
          r"\b(?!decoded\b)\w+\['prerelease'\]\s*[!=]=",
        ),
        'build-metadata stripping (use canonicalReleaseVersion)': "split('+')",
        'semver prerelease compare (use compareReleaseVersions)':
            '_comparePrerelease',
      };
      final List<String> offenders = <String>[];
      for (final File f in <File>[...appUpdateFiles, ...serverUpdateFiles]) {
        final String src = code(f);
        forbidden.forEach((String what, Pattern pattern) {
          if (src.contains(pattern)) offenders.add('${f.path}: $what');
        });
      }
      expect(offenders, isEmpty);
    },
  );

  test(
    'one download engine: no private segment planner or hand-rolled sink',
    () {
      final List<String> offenders = <String>[];
      for (final File f in <File>[...appUpdateFiles, ...serverUpdateFiles]) {
        final String src = code(f);
        for (final String marker in <String>[
          'planDownloadSegments',
          'class DownloadSegment',
          '_concatSegments',
          '.openWrite(',
        ]) {
          if (src.contains(marker)) offenders.add('${f.path}: $marker');
        }
      }
      expect(offenders, isEmpty);
      final String download = File(
        'lib/src/utils/misc/update_checker_download.dart',
      ).readAsStringSync();
      expect(download, contains('ResumableDownloader('));
      expect(download, contains('SegmentedDownloader('));
      final String server = File(
        '../packages/fushi_server/lib/src/self_update/server_self_updater.dart',
      ).readAsStringSync();
      expect(server, contains('ResumableDownloader('));
    },
  );

  test('update_transfer.dart (network / download) imports no UI package', () {
    final String transfer = File(
      'lib/src/utils/misc/update_transfer.dart',
    ).readAsStringSync();
    for (final String ui in <String>[
      'package:material_ui/',
      'package:cupertino_ui/',
      'package:flutter/material.dart',
      'package:flutter/widgets.dart',
      'package:flutter/scheduler.dart',
      'package:flutter/services.dart',
      'package:flutter_markdown/',
      'package:url_launcher/',
      'src/utils/adaptive/',
      'src/utils/components/',
      'show_app_dialog.dart',
    ]) {
      expect(
        transfer,
        isNot(contains(ui)),
        reason: 'transfer must not import $ui',
      );
    }
  });

  test('platform is chosen once, in updaterForCurrentPlatform', () {
    for (final String part in <String>[
      'lib/src/utils/misc/update_checker_release.dart',
      'lib/src/utils/misc/update_checker_ui.dart',
      'lib/src/utils/misc/update_checker_headless.dart',
    ]) {
      expect(
        code(File(part)),
        isNot(contains('Platform.is')),
        reason:
            '$part: ask the PlatformUpdater instead of branching on Platform',
      );
    }
    final String base = code(File('lib/src/utils/misc/platform_updater.dart'));
    final int factory = base.indexOf(
      'PlatformUpdater updaterForCurrentPlatform()',
    );
    expect(factory, isNonNegative);
    final int factoryEnd = base.indexOf('\n}\n', factory);
    final String outside =
        base.substring(0, factory) + base.substring(factoryEnd);
    expect(outside, isNot(contains('Platform.is')));
  });
}
