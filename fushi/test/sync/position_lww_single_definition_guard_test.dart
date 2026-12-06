// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

/// 播放位置 LWW 只有一处定义（第 3 批 H1 复审）。
///
/// 起因：`VideoProgressStore` 曾另写一份与 `resolvePositionLww` 逐行相同的
/// `newestVideoPosition`，续播走一份、落地 / 合并走另一份。两份今天语义一致，可只要
/// 改了其中一份的平局规则，续播、清单卡片与落地就会给出不同的胜者（BUG-4430 一类）。
///
/// 这里钉住三件事：
/// 1. 位置的比较器只有一个：`position_lww.dart` 的 `resolvePositionLww` 先把两侧戳换成
///    可信值（毒戳按 0），再委托寄存器内核的 `compareRegisterLww(kPlaybackPositionRegister,
///    …)`——互联三方判定与 host 写入判定用的同一个；生产 Dart 代码里「拿两个戳比大小」
///    只出现在下面登记过理由的其他 LWW。戳按字段名认：`updatedAtMs`（含 `localUpdatedAtMs` 这类前缀）、
///    `positionAt`、带戳值类型的 `.at`——只认 `updatedAtMs` 会漏掉换了字段名的断点戳
///    比较（`VideoProgressStore.mergeFrom` 曾用 `positionAt` 另比一次，第 4 轮复审）。
///    「比大小」认全等价写法（第 5 轮复审）：中缀 `<` / `>` / `<=` / `>=`、
///    `a.updatedAtMs.compareTo(b.updatedAtMs)`、`max` / `min` / `math.max` /
///    `Comparable.compare` 取两个戳。`==` / `!=` 不算：判「是不是同一个戳」不决定胜者；
/// 2. SQL 里直接引用进度表 `position_at` 列（`<表>_progress.position_at`，不论 SELECT、
///    SET 还是比较）只在备份合并引擎：运行期读写一律经 store，按列名直接摸断点戳的 SQL 只有
///    批量合并这一份（它是这份规则唯一的 SQL 镜像，行为由
///    `backup_merge_video_progress_test.dart` 的「平局取较大位置」钉住）。匹配面故意比
///    「比较」宽：SQL 里的比较还能写成 `MAX(...)`、`CASE`、子查询，逐种认不全；
/// 3. 视频进度的唯一读写口经委托取这份规则，续播页不再自带判定。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_mask.dart';

/// 允许出现戳比较的其他 LWW：相对路径（以 `fushi/` 为 cwd）→ 次数与理由。
const Map<String, ({int count, String why})>
_allowed = <String, ({int count, String why})>{
  'lib/src/media/kavita/kavita_manga_sync.dart': (
    count: 1,
    why: 'Kavita 同步记账超上限时按记账时刻淘汰最旧的条目（排序），不是断点的合并',
  ),
  // 下面四处的 `.at` 不是断点戳，是别的领域对象的时刻，按它排序展示；`.at` 按名字认，
  // 认不出语义，逐个登记（不放宽匹配：排序后取 `.last` 也是一种「挑最新」）。
  'lib/src/pages/implementations/srs/srs_browse_inspector.dart': (
    count: 1,
    why: 'SRS 卡片检视器按复习记录时刻排时间线，不是断点',
  ),
  'lib/src/pages/implementations/srs/srs_edit_history_page.dart': (
    count: 1,
    why: 'SRS 编辑历史按记录时刻倒序列出，不是断点',
  ),
  'lib/src/platform/widget_snapshot.dart': (
    count: 1,
    why: '桌面小组件的 SRS 到期步按到期时刻排序，不是断点',
  ),
  'lib/src/media/music/lyrics/visualizer/modes/hanabi/hanabi_scene.dart': (
    count: 1,
    why: '歌词可视化花火按爆点时刻排序，不是断点',
  ),
  'lib/src/media/video/video_library_overview.dart': (
    count: 1,
    why: '「继续观看」在多条远端条目里挑最近一条，不是两份断点的合并',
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
      'lib/src/sync/backup_merge/backup_merge_engine.dart': (
        count: 2,
        why:
            '备份合并把 resolvePositionLww 的两条规则（严格较新者胜 / 平局取较大位置）'
            '写成批量 UPDATE，是唯一的 SQL 镜像；行为由 '
            'backup_merge_video_progress_test 钉住',
      ),
    };

const String _canonical = '../packages/fushi_engine/lib/sync/position_lww.dart';

/// 一个断点戳操作数（见库文档第 1 条）。
const String _stamp = r'[\w.]*(?:updatedAtMs|positionAt|\.at)\b';

/// 两个戳比大小的全部等价写法（见库文档第 1 条）。
final RegExp _stampCompare = RegExp(
  <String>[
    // 中缀：`a.updatedAtMs > b.updatedAtMs`、`<=` …
    '$_stamp\\s*[<>]=?\\s*$_stamp',
    // `a.updatedAtMs.compareTo(b.updatedAtMs)`
    '$_stamp\\s*\\.compareTo\\(\\s*$_stamp',
    // `max(a.positionAt, b.positionAt)` / `math.min(…)` / `Comparable.compare(…)`
    '\\b(?:max|min|compare)\\s*\\(\\s*$_stamp\\s*,\\s*$_stamp',
  ].join('|'),
  caseSensitive: false,
);

/// SQL 里直接引用进度表的 `position_at` 列（限定了表名的列引用，不论出现在哪个子句）。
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
  test('位置 LWW 不另比戳：唯一定义委托寄存器比较器（其余登记过理由）', () {
    final String canonical = maskComments(File(_canonical).readAsStringSync());
    expect(
      canonical,
      matches(RegExp(r'compareRegisterLww\(\s*kPlaybackPositionRegister,')),
      reason:
          'resolvePositionLww 只能经寄存器内核的比较器（与互联三方判定 / host 写入'
          '判定同一个）比较，不另写戳比较与平局规则',
    );
    expect(
      canonical,
      contains('trustedStoredSyncStamp('),
      reason: '两侧的戳先按可信值看（毒戳按 0，BUG-3367）再比较',
    );
    final Map<String, int> found = _countIn(_stampCompare);
    expect(found.keys, isNot(contains(_canonical)));
    expect(
      found,
      _counts(_allowed),
      reason:
          '新出现了「比较两个戳」的代码：位置 LWW 一律调 '
          'resolvePositionLww / newestVideoPosition / VideoProgressStore.resumePoint，'
          '不另写平局规则；确属别的 LWW 就登记进 _allowed 并写明理由',
    );
  });

  test('SQL 直接引用进度表 position_at 列只在备份合并引擎', () {
    expect(
      _countIn(_sqlStampColumn),
      _counts(_allowedSql),
      reason:
          '新出现了直接引用 *_progress.position_at 列的 SQL：运行期一律经 '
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
