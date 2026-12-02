/// 播放位置 LWW 只有一处定义（第 3 批 H1 复审）。
///
/// 起因：`VideoProgressStore` 曾另写一份与 `resolvePositionLww` 逐行相同的
/// `newestVideoPosition`，续播走一份、落地 / 合并走另一份。两份今天语义一致，可只要
/// 改了其中一份的平局规则，续播、清单卡片与落地就会给出不同的胜者（BUG-4430 一类）。
///
/// 这里钉住两件事：
/// 1. 生产代码里「拿两个 `updatedAtMs` 比大小」只出现在 `position_lww.dart`，以及下面
///    登记过理由的非位置 LWW（书籍双维进度、字幕调轴、「继续观看」挑最近一条）；
/// 2. 视频进度的唯一读写口经委托取这份规则，续播页不再自带判定。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_mask.dart';

/// 允许出现戳比较的非位置 LWW：相对路径（以 `fushi/` 为 cwd）→ 次数与理由。
const Map<String, ({int count, String why})> _allowed =
    <String, ({int count, String why})>{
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
    };

const String _canonical = '../packages/fushi_engine/lib/sync/position_lww.dart';

final RegExp _stampCompare = RegExp(
  r'updatedAtMs\s*[<>]=?\s*[\w.]*updatedAtMs',
  caseSensitive: false,
);

Iterable<File> _dartSources(String root) => Directory(root)
    .listSync(recursive: true)
    .whereType<File>()
    .where((File f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'));

String _rel(File f) => f.path.replaceAll(r'\', '/');

void main() {
  test('位置 LWW 的戳比较只在 position_lww.dart（其余登记过理由）', () {
    final Map<String, int> found = <String, int>{};
    final List<String> roots = <String>[
      'lib',
      for (final FileSystemEntity pkg in Directory('../packages').listSync())
        if (pkg is Directory && Directory('${pkg.path}/lib').existsSync())
          '${pkg.path.replaceAll(r'\', '/')}/lib',
    ];
    for (final String root in roots) {
      for (final File f in _dartSources(root)) {
        final int n = _stampCompare
            .allMatches(maskComments(f.readAsStringSync()))
            .length;
        if (n > 0) found[_rel(f)] = n;
      }
    }
    expect(found.keys, contains(_canonical), reason: '唯一定义必须在 $_canonical');
    found.remove(_canonical);
    expect(
      found,
      <String, int>{
        for (final MapEntry<String, ({int count, String why})> e
            in _allowed.entries)
          e.key: e.value.count,
      },
      reason:
          '新出现了「比较两个 updatedAtMs」的代码：位置 LWW 一律调 '
          'resolvePositionLww / newestVideoPosition / VideoProgressStore.resumePoint，'
          '不另写平局规则；确属非位置 LWW 就登记进 _allowed 并写明理由',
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
