import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/source_guard.dart';

/// 守卫（设计稿 `docs/specs/2026-11-28-progress-only-books-design.md` §5.3）：互联 host 的
/// progress-only 记录在真条目入库时必须被收养——不变式「已提交状态下一个键不会既是真条目
/// 又是记录」。漏收养的后果是那条进度静默丢掉（真条目的位置盖过它，记录永远孤着）。
///
/// 判据：`fushi/lib` 与 `packages/*/lib`（生成代码除外）里每一处往 `epub_books` /
/// `audiobooks` / `video_books` 插行的代码（Drift `into(<表>)` 或裸 SQL `INTO <表>`），必须
/// - 在 fushi_core 的三个入库单点里（[_singleInsertPoints]），且该单点的方法体调了对应的
///   `adoptProgressOnly*`；或
/// - 在批量路径白名单文件里（[_bulkPathFiles]），且该文件调了 `adoptAllProgressOnlyRecords`。
///
/// 新入库路径要么走单点，要么进白名单并在 DB 阶段末尾收养——不然这里红。
const Map<String, ({String table, String signature, List<String> adoptions})>
_singleInsertPoints =
    <String, ({String table, String signature, List<String> adoptions})>{
      'packages/fushi_core/lib/src/database/database_content_misc.part.dart': (
        table: 'epubBooks',
        signature: 'Future<String> insertEpubBook(EpubBooksCompanion book)',
        // 在线漫画书架行也经它入库（v184）：同键的章状态记录一并收养。
        adoptions: <String>[
          'adoptProgressOnlyBooks',
          'adoptProgressOnlyMangaChapters',
        ],
      ),
      'packages/fushi_core/lib/src/database/database_prefs_media.part.dart#audiobooks':
          (
            table: 'audiobooks',
            signature: 'Future<void> ensureAudiobookRow(String bookKey)',
            adoptions: <String>['adoptProgressOnlyAudiobooks'],
          ),
      'packages/fushi_core/lib/src/database/database_prefs_media.part.dart#videoBooks':
          (
            table: 'videoBooks',
            signature:
                'Future<void> _upsertVideoBookInTx(VideoBooksCompanion vb)',
            adoptions: <String>['adoptProgressOnlyVideos'],
          ),
    };

/// 整行 SQL 搬运的批量路径（备份合并导入 / 覆盖恢复）。
const Set<String> _bulkPathFiles = <String>{
  'fushi/lib/src/sync/backup_merge_engine.dart',
  'fushi/lib/src/sync/backup_service/restore.part.dart',
};

final RegExp _driftInsert = RegExp(
  r'into\(\s*(epubBooks|audiobooks|videoBooks)\s*\)',
);
final RegExp _sqlInsert = RegExp(
  r'INTO\s+(epub_books|audiobooks|video_books)\b',
  caseSensitive: false,
);

void main() {
  final String root = p.normalize(p.absolute('..'));

  List<File> sources() => <File>[
    for (final String dir in <String>[
      p.join(root, 'fushi', 'lib'),
      ...Directory(p.join(root, 'packages'))
          .listSync()
          .whereType<Directory>()
          .map((Directory d) => p.join(d.path, 'lib')),
    ])
      if (Directory(dir).existsSync())
        ...Directory(dir)
            .listSync(recursive: true)
            .whereType<File>()
            .where(
              (File f) =>
                  f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'),
            ),
  ];

  String rel(File f) => p.relative(f.path, from: root).replaceAll(r'\', '/');

  test('每处插 epub_books / audiobooks / video_books 的代码都收养 progress-only 记录', () {
    final List<String> offenders = <String>[];
    int sites = 0;
    for (final File f in sources()) {
      final String path = rel(f);
      final String code = maskComments(f.readAsStringSync());
      final List<RegExpMatch> hits = <RegExpMatch>[
        ..._driftInsert.allMatches(code),
        ..._sqlInsert.allMatches(code),
      ];
      if (hits.isEmpty) continue;
      sites += hits.length;
      if (_bulkPathFiles.contains(path)) continue;
      for (final RegExpMatch m in hits) {
        final bool covered = _singleInsertPoints.entries.any(
          (
            MapEntry<
              String,
              ({String table, String signature, List<String> adoptions})
            >
            e,
          ) =>
              e.key.split('#').first == path &&
              e.value.table == m.group(1) &&
              methodBody(code, e.value.signature).contains(m.group(0)!),
        );
        if (!covered) offenders.add('$path: ${m.group(0)}');
      }
    }
    expect(sites, greaterThanOrEqualTo(5), reason: '扫描面不能悄悄变空');
    expect(
      offenders,
      isEmpty,
      reason:
          '新的入库路径没有收养 progress-only 记录：走 fushi_core 的入库单点，或进 '
          '_bulkPathFiles 并在 DB 阶段末尾调 adoptAllProgressOnlyRecords()',
    );
  });

  test('入库单点的方法体调了对应的收养', () {
    for (final MapEntry<
          String,
          ({String table, String signature, List<String> adoptions})
        >
        e
        in _singleInsertPoints.entries) {
      final String code = maskComments(
        File(p.join(root, e.key.split('#').first)).readAsStringSync(),
      );
      final String body = methodBody(code, e.value.signature);
      expect(
        body.contains('into(${e.value.table})'),
        isTrue,
        reason: '${e.value.signature} 不再是 ${e.value.table} 的插入点',
      );
      for (final String adoption in e.value.adoptions) {
        expect(
          containsIdentifier(body, adoption),
          isTrue,
          reason: '${e.value.signature} 没在自己的事务里调 $adoption',
        );
      }
    }
  });

  test('adoptAllProgressOnlyRecords 覆盖每一种记录', () {
    final String code = maskComments(
      File(
        p.join(
          root,
          'packages/fushi_core/lib/src/database/database_progress_only.part.dart',
        ),
      ).readAsStringSync(),
    );
    final String body = methodBody(
      code,
      'Future<void> adoptAllProgressOnlyRecords()',
    );
    for (final String adoption in <String>[
      'adoptProgressOnlyBooks',
      'adoptProgressOnlyAudiobooks',
      'adoptProgressOnlyVideos',
      'adoptProgressOnlyMangaChapters',
    ]) {
      expect(
        containsIdentifier(body, adoption),
        isTrue,
        reason: 'adoptAllProgressOnlyRecords 漏了 $adoption',
      );
    }
  });

  test('批量路径白名单文件都调了 adoptAllProgressOnlyRecords', () {
    for (final String path in _bulkPathFiles) {
      final String code = maskComments(
        File(p.join(root, path)).readAsStringSync(),
      );
      expect(
        containsIdentifier(code, 'adoptAllProgressOnlyRecords'),
        isTrue,
        reason: '$path 在白名单里却没收养',
      );
    }
  });
}
