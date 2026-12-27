-- SRS 捐赠的内容文件（2026-12，src/srs_donations.js；设计 docs/specs/2026-12-11-srs-rwkv-content-lookup.md「C」）。
--
-- 卡片的词与查词事件由客户端在本机用 age（后量子混合收件人 age1pq1，ML-KEM-768 + X25519）加密后上传，存为同一 donorId 的第三个 R2 对象
-- `srs-donations/<donorId>.content.age`，由 `PUT /v1/srs-donations/:donorId/content` 上传。服务端只见密文、解不开；
-- 只给 Fushi 自用（管理端 `GET /v1/admin/srs-donations/content` 拉取），不进 anki-rwkv feed。
-- 与附加文件同一套对齐规则：上传带 `x-donation-revlog-updated-at`，必须等于这一行的 updated_at（内容里的卡 id 与
-- 那份 `.revlog` 同一套映射）；`.revlog` 重传时旧内容文件删掉、两列清空（等客户端补传新的）；撤回一并删。
--
--   srs_donations.content_bytes       内容密文字节数；NULL = 没有内容文件
--   srs_donations.content_updated_at  内容文件上传时刻（ms）；NULL 同上
--
-- 只加可空列：迁移后旧 Worker 照常工作（不读写这两列）。先迁移再部署新 Worker。
ALTER TABLE srs_donations ADD COLUMN content_bytes INTEGER;
ALTER TABLE srs_donations ADD COLUMN content_updated_at INTEGER;
