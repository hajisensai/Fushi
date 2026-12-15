-- 版本首现日索引（2026-12-15，src/installs.js adoptionFirstDays）。
--
-- 为什么：安装统计快照的版本升级进度要每个版本「第一次出现在已验证心跳里的日子」（全历史最小日），
-- 窗口内的行已由单次读取覆盖，窗口之前的只能另查。install_days 原先没有 version 索引，那一条要扫窗口前
-- 的全部行（保留 400 天，随时间涨到整表的 5/6）。部分索引 (version, day) WHERE verified = 1 让每个版本
-- 按索引序取第一条就停，一个版本读约 1 行。写入代价：每条已验证心跳多写一个索引项。
CREATE INDEX IF NOT EXISTS idx_install_days_version_first
  ON install_days (version, day) WHERE verified = 1;
