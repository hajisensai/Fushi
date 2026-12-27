-- SRS 捐赠侧文件（附加文件 / 内容文件）改成每次上传一个独立对象，内容文件加撤回代号（2026-12，src/srs_donations.js）。
--
-- 之前侧文件固定一个 R2 键，上传先覆盖对象、再按条件写行：与「关掉词与查词数据」（DELETE …/content）或另一次上传交错时，
-- 在途上传能在删除之后把内容写回去，或覆盖掉别人刚提交的对象，留下「行说有、R2 没有 / 不是那份」的不一致。现在：
--
--   srs_donations.extras_obj   附加文件当前对象的随机名（R2 键 `srs-donations/<donorId>.<obj>.extras.json.gz`）；
--                              NULL = 迁移前的旧键 `srs-donations/<donorId>.extras.json.gz`（有附加文件时）
--   srs_donations.content_obj  内容文件当前对象的随机名（`srs-donations/<donorId>.<obj>.content.age`）；NULL 同上
--   srs_donations.content_gen  内容撤回代号：DELETE …/content 时 +1。内容上传带上它看到的代号
--                              （`x-donation-content-gen`，取自状态响应的 `contentGen`），提交时代号对不上就是期间被撤回了：
--                              删掉刚写的对象、回 409 content_revoked。
--
-- 上传写到自己的新对象，提交行时同时比对「对齐的 .revlog（updated_at）、当前对象（*_obj）、撤回代号」，成了才删旧对象；
-- 不成只删自己写的那个，不会碰到别人的。只加列：迁移后旧 Worker 照常工作（它不读写这几列）。先迁移再部署新 Worker。
ALTER TABLE srs_donations ADD COLUMN extras_obj TEXT;
ALTER TABLE srs_donations ADD COLUMN content_obj TEXT;
ALTER TABLE srs_donations ADD COLUMN content_gen INTEGER NOT NULL DEFAULT 0;
