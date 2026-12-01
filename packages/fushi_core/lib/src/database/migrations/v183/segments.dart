/// v183 库段的登记顺序——**唯一**一份（设计 §2.5）。
///
/// P0 把所有段 id 按最终顺序登记好，实现位先放 [PendingSegment]；各项 PR 只把自己那一项
/// 换成 [DbSegment] / [DbSegmentGroup]（段体写在自己的 `<项>_*.dart` 里），不调整顺序。
/// 存在 [PendingSegment] 时真实旧库的升级抛 [Batch3IncompleteError]。
///
/// 顺序与依赖：
///
/// | 序 | 段 | 依赖 |
/// |---|---|---|
/// | 0 | `s00/ledger` 建账本表（执行器内建，不在本表） | — |
/// | 1 | `s01/ddl` 全部新表 / 新列 / 新索引 / 触发器 | s00 |
/// | 2 | `i1/identity` 有声书身份回填；`srt_book_*` 两族进 `srt_books` | s01 |
/// | 3 | `f5b/state` 其余状态键族进专用表（§10.1 第 3 条） | s01；排在 d2 前，让 d2 一并改写搬进新表的路径值 |
/// | 4 | `d2/*` 路径值改写，每张表一段（含 `d2/preferences`、`d2/profile_settings`） | s01、i1、f5b |
/// | 5 | `i2/state` 有声书偏好键 → 两张表；删 `audiobooks.follow_audio` | i1 |
/// | 6 | `h1/progress` 视频进度 → `video_progress`；删 `video_books` 三列 | s01 |
/// | 7 | `l1/manga` 本地卷进度 → `manga_chapter_states` | s01 |
/// | 8 | `e3/backfill` 每个来源一段 `e3/source/<id>` | d2、i1 |
/// | 9 | `d3/backfill` 每张属主表一段 `d3/<表>` | d2、i1 |
/// | 10 | `e5/seed` 缺封面的本地视频入列 | d2 |
/// | 11 | `z99/verify` 收尾断言 | 全部 |
library;

import 's01_ddl.dart';
import 'segment.dart';
import 'z99_verify.dart';

/// 段登记表（见库文档）。
final List<V183Step> kV183Steps = List<V183Step>.unmodifiable(<V183Step>[
  const DbSegment('s01/ddl', runS01Ddl, owner: 'P0'),
  const PendingSegment('i1/identity', owner: 'I1'),
  const PendingSegment('f5b/state', owner: 'F5b'),
  const PendingSegment('d2/*', owner: 'D2-core'),
  const PendingSegment('i2/state', owner: 'I2'),
  const PendingSegment('h1/progress', owner: 'H1'),
  const PendingSegment('l1/manga', owner: 'L1'),
  const PendingSegment('e3/backfill', owner: 'E3'),
  const PendingSegment('d3/backfill', owner: 'D3'),
  const PendingSegment('e5/seed', owner: 'E5'),
  const DbSegment('z99/verify', runZ99Verify, owner: 'P0'),
]);

/// `s00/ledger` 的段 id（执行器内建：账本表本身要先建出来才能认领）。
const String kV183LedgerSegmentId = 's00/ledger';

/// 还没实现的段（`<段 id> (<负责 PR>)`）；收口时必须为空。
List<String> pendingV183Segments() => <String>[
  for (final V183Step step in kV183Steps)
    if (step is PendingSegment) '${step.id} (${step.owner})',
];
