-- 0035_install_days_version_index.sql 的首个已发布版本只建了版本首现索引。
-- D1 不会重新运行同名文件。对已应用旧版的实例补齐最早验证日索引，新库幂等。
CREATE INDEX IF NOT EXISTS idx_install_days_verified_day
  ON install_days (day) WHERE verified = 1;
