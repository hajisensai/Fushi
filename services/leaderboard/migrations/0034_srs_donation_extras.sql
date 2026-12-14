-- SRS 复习历史捐赠的附加文件（2026-12，src/srs_donations.js；格式见 docs/srs-donation-data-format.md「Extras file」）。
--
-- `.revlog` 保持纯标准 Anki `Dataset`，它放不下的数字（逐条 revlog 的来源 / 翻面前用时，整份的 UTC 偏移、换日时刻、
-- app 版本）另放一个 gzip 压缩的 JSON 附加文件，作为同一 donorId 的第二个 R2 对象
-- `srs-donations/<donorId>.extras.json.gz`，由 `PUT /v1/srs-donations/:donorId/extras` 上传。附加文件逐条按 revlog id
-- 对齐当时那份 `.revlog`：上传时带 `x-donation-revlog-updated-at`，必须等于这一行的 updated_at；`.revlog` 重传时
-- 旧附加文件删掉、两列清空（等客户端随后补传新的）。
--
--   srs_donations.extras_bytes       附加文件字节数；NULL = 没有附加文件（旧客户端、旧格式、或还没补传）
--   srs_donations.extras_updated_at  附加文件上传时刻（ms）；NULL 同上
--
-- 只加可空列：迁移后旧 Worker 照常工作（不读写这两列）。先迁移再部署新 Worker。
ALTER TABLE srs_donations ADD COLUMN extras_bytes INTEGER;
ALTER TABLE srs_donations ADD COLUMN extras_updated_at INTEGER;
