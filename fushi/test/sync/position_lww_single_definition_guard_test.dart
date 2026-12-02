/// 播放位置 LWW 只有一处定义（第 3 批 H1 复审）。
///
/// 起因：`VideoProgressStore` 曾另写一份与 `resolvePositionLww` 逐行相同的
/// `newestVideoPosition`，续播走一份、落地 / 合并走另一份。两份今天语义一致，可只要
/// 改了其中一份的平局规则，续播、清单卡片与落地就会给出不同的胜者（BUG-4430 一类）。
///
/// 这里钉住三件事：
/// 1. 生产 Dart 代码里「拿两个戳比大小」只出现在 `position_lww.dart`，以及下面登记过
///    理由的其他 LWW。戳按字段名认：`updatedAtMs`（含 `localUpdatedAtMs` 这类前缀）、
///    `positionAt`、带戳值类型的 `.at`——只认 `updatedAtMs` 会漏掉换了字段名的断点戳
///    比较（`VideoProgressStore.mergeFrom` 曾用 `positionAt` 另比一次，第 4 轮复审）；
/// 2. SQL 里对进度表 `position_at` 列的比较只在备份合并引擎（批量合并只能用 SQL 写，
///    它是这份规则唯一的 SQL 镜像，行为由 `backup_merge_video_progress_test.dart` 的
///    「平局取较大位置」钉住）；
/// 3. 视频进度的唯一读写口经委托取这份规则，续播页不再自带判定。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_mask.dart';

/// 允许出现戳比较的其他 LWW：相对路径（以 `fushi/` 为 cwd）→ 次数与理由。
const Map<String, ({int count, String why})>
_allowed = <String, ({int count, String why})>{
  '../packages/fushi_engine/lib/sync/fushi_library_host_service.dart': (
    count: 4,
    why:
        '书籍进度 resolveBookProgressSync（双维位置，胜者是整条进度）2 处 + '
        '书籍进度写入判定 resolveLiveBookProgressWrite 的「同位置且上报戳不新」1 处 + '
        '字幕调轴 resolveDelayLww（平局规则不同：调轴可负）1 处',
  ),
  'lib/src/sync/interconnect_book_progress_sync.dart': (
    count: 1,
    why: '书籍进度三方判定（双维位置）',
  ),
  'lib/src/media/video/video_library_overview.dart': (
    count: 1,
    why: '「继续观看」在多条远端条目里挑最近一条，不是两份断点的合并',
  ),
  '../packages/fushi_core/lib/src/database/state_sync.dart': (
    count: 1,
    why: '状态字段（播放设置等）多端折叠，平局按值编码字典序，与位置无关',
  ),
  '../packages/fushi_core/lib/src/database/migrations/v183/f5b_state.dart': (
    count: 1,
    why: 'F5b 迁移一次性折叠逐条播放设置的多份快照，不是断点',
  ),
  '../packages/fushi_core/lib/src/database/migrations/v183/h1_progress.dart': (
    count: 1,
    why:
        'H1 迁移一次性合并 v182 本机行与各 Profile 快照：设计 §3.6 规定平局保留先到'
        '的来源（本机行优先），与运行期「平局取较大位置」故意不同；fushi_core 也'
        '不能依赖 fushi_engine 里的 position_lww.dart',
  ),
};

/// 允许出现「进度表 `position_at` 列比较」的 SQL：相对路径 → 次数与理由。
const Map<String, ({int count, String why})> _allowedSql =
    <String, ({int count, String why})>{
      'lib/src/sync/backup_merge_engine.dart': (
        count: 2,
        why:
            '备份合并把 resolvePositionLww 的两条规则（严格较新者胜 / 平局取较大位置）'
            '写成批量 UPDATE，是唯一的 SQL 镜像；行为由 '
            'backup_merge_video_progress_test 钉住',
      ),
    };

const String _canonical = '../packages/fushi_engine/lib/sync/position_lww.dart';

final RegExp _stampCompare = RegExp(
  r'(?:updatedAtMs|positionAt|\.at)\s*[<>]=?\s*[\w.]*'
  r'(?:updatedAtMs|positionAt|\.at)\b',
  caseSensitive: false,
);

/// SQL 里限定到进度表的 `position_at` 列（比较的目标侧必是限定了表名的列）。
final RegExp _sqlStampColumn = RegExp(r'\b\w+_progress\.position_at\b');

Iterable<File> _dartSources(String root) => Directory(root)
    .listSync(recursive: true)
    .whereType<File>()
    .where((File f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'));

String _rel(File f) => f.path.replaceAll(r'\', '/');

/// 生产代码（app 与各 package 的 `lib/`）里 [pattern] 的命中次数，注释不算。
Map<String, int> _countIn(RegExp pattern) {
  final Map<String, int> found = <String, int>{};
  final List<String> roots = <String>[
    'lib',
    for (final FileSystemEntity pkg in Directory('../packages').listSync())
      if (pkg is Directory && Directory('${pkg.path}/lib').existsSync())
        '${pkg.path.replaceAll(r'\', '/')}/lib',
  ];
  for (final String root in roots) {
    for (final File f in _dartSources(root)) {
      final int n = pattern
          .allMatches(maskComments(f.readAsStringSync()))
          .length;
      if (n > 0) found[_rel(f)] = n;
    }
  }
  return found;
}

Map<String, int> _counts(
  Map<String, ({int count, String why})> allowed,
) => <String, int>{
  for (final MapEntry<String, ({int count, String why})> e in allowed.entries)
    e.key: e.value.count,
};

void main() {
  test('位置 LWW 的戳比较只在 position_lww.dart（其余登记过理由）', () {
    final Map<String, int> found = _countIn(_stampCompare);
    expect(found.keys, contains(_canonical), reason: '唯一定义必须在 $_canonical');
    found.remove(_canonical);
    expect(
      found,
      _counts(_allowed),
      reason:
          '新出现了「比较两个戳」的代码：位置 LWW 一律调 '
          'resolvePositionLww / newestVideoPosition / VideoProgressStore.resumePoint，'
          '不另写平局规则；确属别的 LWW 就登记进 _allowed 并写明理由',
    );
  });

  test('SQL 里的进度表断点戳比较只在备份合并引擎', () {
    expect(
      _countIn(_sqlStampColumn),
      _counts(_allowedSql),
      reason:
          '新出现了 SQL 里的 *_progress.position_at 比较：运行期一律经 '
          'VideoProgressStore / AudiobookStateStore 走 resolvePositionLww；'
          '确属批量合并的 SQL 镜像就登记进 _allowedSql 并补行为测试',
    );
  });

  test('视频进度读写口与续播判定委托同一份规则', () {
    final String store = maskComments(
      File(
        '../packages/fushi_engine/lib/media/video/progress/video_progress_store.dart',
      ).readAsStringSync(),
    );
    final int at = store.indexOf('VideoPositionStamp newestVideoPosition(');
    expect(at, greaterThan(0));
    expect(
      store.substring(at, store.indexOf(';', at)),
      contains('resolvePositionLww('),
      reason: 'newestVideoPosition 只能委托 resolvePositionLww',
    );
    final String resume = maskComments(
      File('lib/src/media/video/remote_video_resume.dart').readAsStringSync(),
    );
    expect(resume, contains('.resumePoint('));
    expect(resume, isNot(contains('resolvePositionLww')));
  });
}
