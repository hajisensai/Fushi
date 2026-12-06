/// v183 库段与宿主文件步骤的登记——**唯一**一份（设计 §2.5）。
///
/// P0 把所有段 id 按最终顺序登记好，实现位先放 [PendingSegment]；各项 PR 只把自己那一项
/// 换成 [DbSegment] / [DbSegmentGroup]（段体写在自己的 `<项>_*.dart` 里），不调整顺序。
/// 宿主文件步骤登记在 [V183HostStepId]：实现 PR 把自己那一项的 `implemented` 改成 true，
/// 同时在宿主的步骤清单里把 `PendingHostStep` 换成 `FileHostStep`（执行器在生产上下文里
/// 核对两者一致）。存在未实现的段**或**宿主步骤时，真实旧库的升级抛
/// [Batch3IncompleteError]（[pendingV183Segments]）。
///
/// 顺序与依赖：
///
/// | 序 | 段 | 依赖 |
/// |---|---|---|
/// | 0 | `s00/ledger` 建账本表（执行器内建，不在本表） | — |
/// | 1 | `s01/ddl` 全部新表 / 新列 / 新索引 / 触发器 | s00 |
/// | 2 | `i1/identity` 有声书身份回填；`srt_book_*` 两族进 `srt_books` | s01 |
/// | 3 | `f5b/state` 其余状态键族进专用表（§10.1 第 3 条） | s01；排在 d2 前，让 d2 一并改写搬进新表的路径值 |
/// | 4 | `d2/paths` 路径值改写，每张表一段（含 `d2/preferences`、`d2/profile_settings`） | s01、i1、f5b |
/// | 5 | `i2/state` 有声书偏好键 → 两张表；删 `audiobooks.follow_audio`（死数据，不回填） | s01、i1（i1 先把配对行 uid 命名空间的状态键并进正文 bookKey，i2 只按 progressKey 搬） |
/// | 6 | `h1/progress` 视频进度 → `video_progress`；删 `video_books` 三列 | s01 |
/// | 7 | `l1/manga` 本地卷进度 → `manga_chapter_states` | s01 |
/// | 8 | `e3/backfill` 每个来源一段 `e3/source/<id>` | d2、i1 |
/// | 9 | `d3/backfill` 每张属主表一段 `d3/<表>` | d2、i1 |
/// | 10 | `e5/seed` 缺封面的本地视频入列 | d2 |
/// | 11 | `z99/verify` 收尾断言 | 全部 |
///
/// 账本口径：登记表里的每一项（单段、段组）各记一行；段组另外为展开出来的每段各记一行
/// （`d2/<表>`、`e3/source/<id>`、`d3/<表>`），组 id 在组内各段都提交后才记。新装库只记
/// 登记项本身（没有存量可展开）。所以两条路径上「登记项 id 都在账本里」恒成立。
library;

import 'd2_paths.dart';
import 'd3_backfill.dart';
import 'e3_backfill.dart';
import 'e5_seed.dart';
import 'f5b_state.dart';
import 'h1_progress.dart';
import 'i1_identity.dart';
import 'i2_state.dart';
import 'l1_manga.dart';
import 's01_ddl.dart';
import 'segment.dart';
import 'z99_verify.dart';

/// 段登记表（见库文档）。
final List<V183Step> kV183Steps = List<V183Step>.unmodifiable(<V183Step>[
  const DbSegment('s01/ddl', runS01Ddl, owner: 'P0'),
  const DbSegment('i1/identity', runI1Identity, owner: 'I1'),
  const DbSegment('f5b/state', runF5bState, owner: 'F5b'),
  const DbSegmentGroup('d2/paths', expandD2Paths, owner: 'D2-core'),
  const DbSegment('i2/state', runI2State, owner: 'I2'),
  const DbSegment('h1/progress', runH1Progress, owner: 'H1'),
  const DbSegment('l1/manga', runL1Manga, owner: 'L1'),
  const DbSegmentGroup('e3/backfill', expandE3Backfill, owner: 'E3'),
  const DbSegmentGroup('d3/backfill', expandD3Backfill, owner: 'D3'),
  const DbSegment('e5/seed', runE5Seed, owner: 'E5'),
  const DbSegment('z99/verify', runZ99Verify, owner: 'P0'),
]);

/// `s00/ledger` 的段 id（执行器内建：账本表本身要先建出来才能认领）。
const String kV183LedgerSegmentId = 's00/ledger';

/// 还没实现的库段与宿主文件步骤（`<id> (<负责 PR>)`）；收口时必须为空。
///
/// 宿主步骤也算：升级门在开库时（库还在 182）就要拦住半套迁移，等库已到 183、宿主执行器
/// 跑起来时再发现某个步骤没实现就晚了——已装的 LNReader 插件、旧下载计划会在新版里
/// 「消失」（源文件还在，但没人读）。
List<String> pendingV183Segments() => <String>[
  for (final V183Step step in kV183Steps)
    if (step is PendingSegment) '${step.id} (${step.owner})',
  for (final V183HostStepId step in V183HostStepId.values)
    if (!step.implemented) '${step.id} (${step.owner})',
];

/// 宿主跑在哪边。
enum HostStepSide {
  /// app 主进程。
  app,

  /// 无头服务端。
  server,
}

/// 第 3 批的宿主文件步骤（顺序即执行顺序，设计 §2.5 H1–H4）。账本 id = [id]，
/// `kind = host`。
///
/// 步骤实现写在宿主里（`fushi_engine/lib/foundation/host_steps.dart` 的 `FileHostStep`，
/// 运行期才拿得到目录等依赖），但「实现了没有」登记在这里：开库升级门
/// （[pendingV183Segments]）在库还没升上去之前就要知道。
enum V183HostStepId {
  /// `<support>/local_audio_<时间戳>.db` → `<support>/local_audio/`；`window_icon_*.png`
  /// → 固定目录；同事务改对应 `StoredPath` 值（D2-app）。
  d2LayoutApp(
    'd2/layout_app',
    HostStepSide.app,
    owner: 'D2-app',
    implemented: true,
  ),

  /// v182 服务端目录布局 → 与 app 同布局（词典、互联基目录、下载、本地音频库…；D2-server，§10 Q9）。
  d2LayoutServer(
    'd2/layout_server',
    HostStepSide.server,
    owner: 'D2-server',
    implemented: true,
  ),

  /// `<数据根>/lnreader/state.json` 与 `storage/*.json` → 三张 `lnreader_*` 表（M2b）。
  m2LnreaderImport(
    'm2/lnreader_import',
    HostStepSide.app,
    owner: 'M2b',
    implemented: true,
  ),

  /// 旧版留下的 JSON 下载计划最后导入一次（N1）。
  n1LegacyPlansFinal(
    'n1/legacy_plans_final',
    HostStepSide.app,
    owner: 'N1',
    implemented: true,
  );

  const V183HostStepId(
    this.id,
    this.side, {
    required this.owner,
    required this.implemented,
  });

  /// 账本 id。
  final String id;

  /// 跑在哪个宿主上。
  final HostStepSide side;

  /// 负责实现的 PR（设计 §8 的 PR 名），诊断与 [Batch3IncompleteError] 用。
  final String owner;

  /// 宿主步骤清单里是不是已换成 `FileHostStep`（见类文档）。
  final bool implemented;

  /// [side] 上的全部步骤（按执行顺序）。
  static List<V183HostStepId> on(HostStepSide side) => <V183HostStepId>[
    for (final V183HostStepId step in values)
      if (step.side == side) step,
  ];
}
