/// `e5/seed`：给缺封面的本地视频入列封面作业（设计 §3.4、§2.5 第 10 序）。
///
/// 182 的库里，「缺封面的本地视频行」由视频库页的会话级回填（`_maybeBackfillCovers` +
/// `CoverBackfillLedger`）逐次补，没有持久状态；v183 起这件事归入库后增强队列
/// `library_enrichment_jobs`，所以升级时把存量的缺口一次入列，宿主的 worker 起来就接着做。
///
/// 排在 `d2/paths` 之后：此时 `video_books.video_path` 已是 `StoredPath` 文本形态。本地 =
/// `fushi-root://`（受管根）、`fushi-ext:`（根外的本机路径）、`fushi-src://<id>/`且该来源
/// 的传输是 `local`；`http(s)` 等 URL 与网络来源下的行不入列（抽帧不碰网络）。本地播放
/// 列表清单、`.strm` 等抽不出帧的行入列后由 worker 判「无本地帧可抽」直接删掉，这里不重抄
/// 运行期的判据。
///
/// 失败记账没有可搬的旧数据（旧账本只在内存里），作业全部从 `pending` 起。
library;

import 'package:drift/drift.dart';

import '../../../storage/stored_path.dart';
import '../../database.dart';
import 'segment.dart';

/// `e5/seed` 的段体。
Future<void> runE5Seed(V183SegmentContext ctx) async {
  final FushiDatabase db = ctx.db;
  final int now = DateTime.now().millisecondsSinceEpoch;
  final int seeded = await db.customUpdate(
    'INSERT OR IGNORE INTO library_enrichment_jobs '
    '(unit_type, unit_uid, job_kind, state, attempts, created_at, updated_at) '
    "SELECT 'video', v.book_uid, 'cover', 'pending', 0, ?1, ?1 "
    'FROM video_books v '
    "WHERE (v.cover_path IS NULL OR v.cover_path = '') AND ("
    'substr(v.video_path, 1, length(?2)) = ?2 '
    'OR substr(v.video_path, 1, length(?3)) = ?3 '
    'OR EXISTS (SELECT 1 FROM media_sources s '
    "WHERE s.transport = 'local' "
    'AND substr(v.video_path, 1, length(?4 || s.id || ?5)) = ?4 || s.id || ?5))',
    variables: <Variable<Object>>[
      Variable<int>(now),
      const Variable<String>(StoredPath.rootPrefix),
      const Variable<String>(StoredPath.externalPrefix),
      const Variable<String>(StoredPath.sourcePrefix),
      const Variable<String>('/'),
    ],
    updates: <TableInfo<Table, Object?>>{db.libraryEnrichmentJobs},
    updateKind: UpdateKind.insert,
  );
  ctx.detail['videoCoverJobs'] = seeded;
}
