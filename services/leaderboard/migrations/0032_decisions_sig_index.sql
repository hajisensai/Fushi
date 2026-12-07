-- 拍板台变化签名走索引（2026-12-07，src/decisions.js decisionsSig）。
--
-- 为什么：decisionsSig 原来是 COUNT(*) + MAX(updated_at)，两者都要扫全表（~1000 行 / 次）；它在每次
-- 打开处理台、轮询 decisions.json、CLI 拉列表时都跑，且现在还是列表缓存的键。签名改成
-- MAX(rowid) + MAX(updated_at) + MAX(note id)：rowid 与 note id 本来就是 O(1)，这里补上 updated_at 的索引。
CREATE INDEX IF NOT EXISTS decisions_updated ON decisions (updated_at);
