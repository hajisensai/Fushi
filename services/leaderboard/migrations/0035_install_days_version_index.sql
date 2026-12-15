-- 已验证心跳的首现日索引（2026-12-15，src/installs.js adoptionFirstDays / firstVerifiedDay）。
--
-- 为什么：安装统计快照的版本升级进度要每个版本「第一次出现在已验证心跳里的日子」（全历史最小日），
-- 窗口内的行已由单次读取覆盖，窗口之前的只能另查。install_days 原先没有 version 索引，那一条要扫窗口前
-- 的全部行（保留 400 天，随时间涨到整表的 5/6）。部分索引 (version, day) WHERE verified = 1 让每个版本
-- 按索引序取第一条就停，一个版本读约 1 行。
--
-- 留存的 seeded 判定要「全历史最早的已验证心跳日」。没有按 day 排的已验证索引时，它只能沿 PK 的 day 序跳过
-- 最早那段未验证行；而且上面那条部分索引对 `WHERE verified = 1 ORDER BY day` 是覆盖索引，规划器会改走
-- 「整条部分索引扫一遍 + 临时 B 树排序」（≈ 全部已验证行），每次重算白读几万行。部分索引 (day) WHERE verified = 1
-- 让它按索引序取第一条就停，读 1 行。
--
-- 写入代价：每条已验证心跳多写两个索引项。
CREATE INDEX IF NOT EXISTS idx_install_days_version_first
  ON install_days (version, day) WHERE verified = 1;
CREATE INDEX IF NOT EXISTS idx_install_days_verified_day
  ON install_days (day) WHERE verified = 1;
