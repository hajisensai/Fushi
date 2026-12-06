// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// 源码守卫（batch4 N5）：下载任务的内容形态与视频库命名各只有一处实现。
//
// 1. `organization_policy` 列的字符串只在 `video_download_organization.dart` 里编解码。
//    以前管线各阶段、订阅服务、旧计划导入器、任务面板各自比较 / 拼接
//    `'library'` / `'legacy'` / `'discovery-<kind>'`，每加一种形态就要在入队、整理、
//    字幕、入库、刮削、补救各处加分支，漏一处就静默走错流程。现在一律读
//    `job.organization`（穷尽 `switch` / 能力位），落库写 `.stored`。
// 2. 视频库磁盘布局（`Season XX`、`SxxEyy`）只在 `video_library_naming.dart` 里拼。
//    下载整理器、库内整理、在场判定各写一份时，靠注释「与下载整理器同一形态」
//    人工对齐，一处改了另一处就把同一作品拆进两个目录。
// 3. 集记号全应用只有一种写法（补零 `S01E02`，无季号 `E02`），磁盘命名与展示共用
//    `videoEpisodeToken`；只有季用 `videoSeasonToken`。以前展示另有不补零的
//    `videoEpisodeShortLabel`，同一 Jellyfin 客户端里一处补零一处不补；Jellyfin、Plex、
//    Netflix、副屏、CLI 各拼一份时改一处就分叉（batch6 N5；2026-12-06 拍板
//    design-video-episode-token-padding 统一补零、删掉不补零那种）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../../helpers/source_guard.dart';

/// 扫描的源码根（相对 `fushi/`）。
const List<String> _roots = <String>[
  'lib',
  '../packages/fushi_engine/lib',
  '../packages/fushi_server/lib',
  '../packages/fushi_cli/lib',
];

/// 按字符串判断 / 拼接内容形态。
final List<RegExp> _organizationPatterns = <RegExp>[
  RegExp(r'organizationPolicy\s*[!=]='),
  RegExp(r'''organizationPolicy:\s*(const\s+)?Value<String>\(\s*['"]'''),
  RegExp(r'''['"](discovery|download-only)-\$\{?\w*[kK]ind'''),
];

/// 视频库命名的手拼：`'Season $n'` 目录名与补零的 `S..E..` 集号。
final List<RegExp> _namingPatterns = <RegExp>[
  RegExp(r'''['"]Season \$'''),
  RegExp(r'''['"]S\$\{[^}]*padLeft\(2'''),
];

/// 集记号的手拼：字符串插值里紧跟在 `S` / `E` 后的 `$`（`'S${season}E$episode'`、
/// `'E$n'`、`' S${spec.season}'`、`'$series S$season'`）。前面是标识符字符的
/// （`NOTES$count`）不算。
final List<RegExp> _episodeTokenPatterns = <RegExp>[
  RegExp(r'(?<![\w\\$])[SE]\$\{?[A-Za-z_(]'),
];

/// 集记号守卫的豁免：唯一实现本身；冻结的持久键 `videoEpisodeKey`（与集记号同形
/// 但是持久化格式，不能跟着变）；AniDB 自己的特典集号写法 `S1`（AniDB 数据里的
/// 原样编号，不是本应用的集记号）。
const Set<String> _episodeTokenAllowed = <String>{
  _namingFile,
  '../packages/fushi_engine/lib/media/video/download/video_library_presence.dart',
  '../packages/fushi_engine/lib/media/video/metadata/anidb_video_metadata_provider.dart',
};

/// 视频库命名守卫的扫描范围：磁盘布局相关的目录（元数据提供方用 `Season N` 当
/// 季标题兜底，那是展示文本，不在此列）。
const List<String> _namingRoots = <String>[
  '../packages/fushi_engine/lib/media/video/download',
  '../packages/fushi_engine/lib/media/video/organize',
  'lib/src/ops',
];

const String _organizationFile =
    '../packages/fushi_engine/lib/media/video/download/video_download_organization.dart';
const String _namingFile =
    '../packages/fushi_engine/lib/media/video/video_library_naming.dart';

/// [source] 里代码（注释掩掉后）命中 [patterns] 的行，形如 `行号: 源码行`。
List<String> _hits(String source, List<RegExp> patterns) {
  final List<String> hits = <String>[];
  final List<String> lines = source.split('\n');
  final List<String> code = maskComments(source).split('\n');
  for (int i = 0; i < lines.length; i++) {
    if (patterns.any((RegExp pattern) => pattern.hasMatch(code[i]))) {
      hits.add('${i + 1}: ${lines[i].trimLeft()}');
    }
  }
  return hits;
}

Map<String, List<String>> _scan(
  List<String> roots,
  List<RegExp> patterns,
  Set<String> allowed,
) {
  final Map<String, List<String>> offenders = <String, List<String>>{};
  int scanned = 0;
  for (final String root in roots) {
    final Directory dir = Directory(root);
    expect(dir.existsSync(), isTrue, reason: '扫描根 $root 不存在（路径变了要同步本守卫）');
    for (final FileSystemEntity entity in dir.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      // 生成文件（strings.g.dart 的 i18n 文案等）不是手写代码，不在守卫范围。
      if (entity.path.endsWith('.g.dart')) continue;
      scanned++;
      final String rel = p.posix.joinAll(p.split(entity.path));
      if (allowed.contains(rel)) continue;
      final List<String> hits = _hits(entity.readAsStringSync(), patterns);
      if (hits.isNotEmpty) offenders[rel] = hits;
    }
  }
  expect(scanned, greaterThan(10), reason: '扫描根下应有源码，0 说明路径错了');
  return offenders;
}

void main() {
  test('扫描器自检', () {
    const String sample = r'''
  if (job.organizationPolicy == 'legacy') return;
  // if (job.organizationPolicy != 'library') 只是注释
  organizationPolicy: const Value<String>('library'),
  final String policy = 'discovery-$kind';
  final String key = 'discovery-${item.id}';
  final String dir = 'Season $season';
  final String token = 'S${season.toString().padLeft(2, '0')}E01';
  final String title = 'Season of love';
  final String where = 'S${seasonNumber}E$number';
  final String key = 'S${videoNumberToken(season)}E${videoNumberToken(ep)}';
  final String chip = 'E$episode';
  final String cli = ' S${spec.season}';
  final String seasonTitle = '$series S$season';
  final String notes = 'NOTES$count';
  final String ok = videoEpisodeToken(season, episode);
''';
    expect(_hits(sample, _organizationPatterns), <String>[
      "1: if (job.organizationPolicy == 'legacy') return;",
      "3: organizationPolicy: const Value<String>('library'),",
      r"4: final String policy = 'discovery-$kind';",
    ]);
    expect(_hits(sample, _namingPatterns), <String>[
      r"6: final String dir = 'Season $season';",
      r"7: final String token = 'S${season.toString().padLeft(2, '0')}E01';",
    ]);
    expect(_hits(sample, _episodeTokenPatterns), <String>[
      r"7: final String token = 'S${season.toString().padLeft(2, '0')}E01';",
      r"9: final String where = 'S${seasonNumber}E$number';",
      r"10: final String key = 'S${videoNumberToken(season)}E${videoNumberToken(ep)}';",
      r"11: final String chip = 'E$episode';",
      r"12: final String cli = ' S${spec.season}';",
      r"13: final String seasonTitle = '$series S$season';",
    ]);
  });

  test('内容形态只经 VideoDownloadOrganization 编解码', () {
    expect(File(_organizationFile).existsSync(), isTrue);
    expect(
      _scan(_roots, _organizationPatterns, <String>{_organizationFile}),
      isEmpty,
      reason:
          '按字符串判断 / 拼接 organizationPolicy 会绕开形态的穷尽 switch：'
          '读 job.organization，写 VideoDownloadOrganization.stored',
    );
  });

  test('视频库命名只经 video_library_naming.dart', () {
    expect(File(_namingFile).existsSync(), isTrue);
    expect(
      _scan(_namingRoots, _namingPatterns, <String>{_namingFile}),
      isEmpty,
      reason:
          '季目录名 / SxxEyy 手拼会和下载整理器、库内整理分叉：改用 '
          'videoSeasonDirectoryName / videoEpisodeToken',
    );
  });

  test('集记号只经 video_library_naming.dart', () {
    expect(
      _scan(_roots, _episodeTokenPatterns, _episodeTokenAllowed),
      isEmpty,
      reason:
          '手拼 S1E2 / E2 / S1 会和磁盘命名、别的客户端分叉（同一 Jellyfin 里一处补零'
          '一处不补）：集记号一律用 videoEpisodeToken（无季号传 null），只有季用 '
          'videoSeasonToken，集号带小数用 videoFractionalEpisodeToken',
    );
  });
}
