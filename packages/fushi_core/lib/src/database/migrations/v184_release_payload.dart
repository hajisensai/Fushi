/// v184（第 6 批 N5）：下载任务的发布载荷形态落库。
///
/// `video_download_jobs.release_payload`（引擎 `ReleasePayload` 的 `.stored`）此前不存在：
/// 入库、字幕、删除对账各自从文件行反推「这是原盘 / 剧集包夹带并列作品 / 一颗种子多部
/// 电影 / 散装」。v184 起整理阶段（materialize）按整理计划写下形态，之后的阶段只读它。
///
/// 本台阶加列，并给**已过整理**的存量任务按文件行回填一次，判据与 v183 代码的反推逐条
/// 对应（第一条命中即定）：
///
/// 1. `disc`：受管视频（`library`）任务没有任何已落位的 `video` 行，但有已排布的盘内文件
///    （`other` 行的目标路径落在 `BDMV/` / `VIDEO_TS/` 下，或是 `.iso`；`BDMV` /
///    `VIDEO_TS` 精确大小写，与扫描器认盘同一口径）。旧代码：`files.isEmpty` 且
///    `videoDownloadJobDiscs` 非空。
/// 2. `siblingWorks`：受管剧集任务有「`video` 行、没有集号」——旧代码
///    `isVideoDownloadSiblingWorkRow` 的隐式编码（v184 起删除，改读载荷）。
/// 3. `collectionPack`：电影任务有多于一条已落位的 `video` 行（BUG-2007 多部电影一个种子）。
/// 4. 其余 `loose`。
///
/// 「已过整理」= 落视频库的形态（`library` / `legacy`）且阶段已到 `subtitle` / `import` /
/// `scrape`（含停在这些阶段的已完成 / 待处理 / 失败任务），或受管任务停在 `organize` 但
/// 整理意图已写下（任一文件行有 `target_relative_path`：崩溃重放不重算计划，直接往下走）。
/// 其余任务（入队、下载中、整理还没写意图、发现导入 / 只下载形态）保持 NULL，整理阶段
/// 照常写入。任务行与文件行都不删不改，只多写一列。
library;

import 'package:drift/drift.dart';

/// 存量回填语句（见库文档的判据）。只改 `release_payload IS NULL` 的行，重跑幂等。
const String kV184ReleasePayloadBackfillSql = '''
UPDATE video_download_jobs SET release_payload = CASE
  WHEN video_download_jobs.organization_policy = 'library'
    AND NOT EXISTS (
      SELECT 1 FROM video_download_job_files f
      WHERE f.job_id = video_download_jobs.job_id
        AND f.kind = 'video' AND f.final_absolute_path IS NOT NULL
    )
    AND EXISTS (
      SELECT 1 FROM video_download_job_files f
      WHERE f.job_id = video_download_jobs.job_id
        AND f.kind = 'other' AND f.selected = 1
        AND f.final_absolute_path IS NOT NULL
        AND f.target_relative_path IS NOT NULL
        AND (instr(f.target_relative_path, 'BDMV/') > 0
          OR instr(f.target_relative_path, 'VIDEO_TS/') > 0
          OR lower(f.target_relative_path) LIKE '%.iso')
    )
    THEN 'disc'
  WHEN video_download_jobs.organization_policy = 'library'
    AND video_download_jobs.media_kind = 'tv'
    AND EXISTS (
      SELECT 1 FROM video_download_job_files f
      WHERE f.job_id = video_download_jobs.job_id
        AND f.kind = 'video' AND f.episode IS NULL
    )
    THEN 'siblingWorks'
  WHEN video_download_jobs.media_kind = 'movie'
    AND (
      SELECT count(*) FROM video_download_job_files f
      WHERE f.job_id = video_download_jobs.job_id
        AND f.kind = 'video' AND f.final_absolute_path IS NOT NULL
    ) > 1
    THEN 'collectionPack'
  ELSE 'loose'
END
WHERE release_payload IS NULL
  AND organization_policy IN ('library', 'legacy')
  AND (
    stage IN ('subtitle', 'import', 'scrape')
    OR (
      stage = 'organize'
      AND organization_policy = 'library'
      AND EXISTS (
        SELECT 1 FROM video_download_job_files f
        WHERE f.job_id = video_download_jobs.job_id
          AND f.target_relative_path IS NOT NULL
      )
    )
  )
''';

/// 跑 v184：加列 + 回填。[addColumn] 由调用方用生成的表定义加列（drift 的
/// `Migrator.addColumn`），这里不手写 DDL。新索引是表类上的 `@TableIndex`，由阶梯收尾
/// 统一建。
Future<void> runV184ReleasePayload({
  required Future<void> Function() addColumn,
  required DatabaseConnectionUser db,
}) async {
  await addColumn();
  await db.customStatement(kV184ReleasePayloadBackfillSql);
}
