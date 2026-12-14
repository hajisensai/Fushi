-- AI 用量明细（2026-12-01，src/ai_usage_detail.js；处理台 GET /dev/usage，只有开发者会话能看）。
-- 与公开页的 ai_usage_daily（0019，只有「日 × 模型」计数）分开：这里多了项目目录名与会话 id 前缀，不对外。
-- 上传端 tool/claude_usage_upload.mjs（明细汇总在 tool/agent_usage_detail.mjs）每次发某台机器若干天的完整明细，
-- 服务端对其中每一天先删该（day, source）再整批写入，重传幂等。
--
-- ai_usage_detail：UTC 日 × 机器 × harness（claude / codex / agy / other）× 模型 × 项目 × kind（main 主会话 / sub 子任务）。
--   cache_write 含 cache_write_1h（1 小时档的缓存写，折算费用时按 2 × 输入价）。
--   cold_n 冷启动次数；cold_idle / cold_compact / cold_model / cold_other 是各原因重算的 token（会话第一条不算冷启动）。
CREATE TABLE ai_usage_detail (
  day TEXT NOT NULL,
  source TEXT NOT NULL,
  harness TEXT NOT NULL,
  model TEXT NOT NULL,
  project TEXT NOT NULL,
  kind TEXT NOT NULL,
  requests INTEGER NOT NULL,
  input INTEGER NOT NULL,
  output INTEGER NOT NULL,
  cache_read INTEGER NOT NULL,
  cache_write INTEGER NOT NULL,
  cache_write_1h INTEGER NOT NULL,
  cold_n INTEGER NOT NULL,
  cold_idle INTEGER NOT NULL,
  cold_compact INTEGER NOT NULL,
  cold_model INTEGER NOT NULL,
  cold_other INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (day, source, harness, model, project, kind)
);

-- ai_usage_sessions：每天每台机器的「会话 × 模型」明细（一天最多 400 行，超了上传端留用量最大的）。
--   按模型分行，会话费用才能各按各的单价算。sid 会话 id 前 12 位；
--   main_n / main_ctx 主会话请求数与输入侧 token 累计（平均上下文 = 二者相除）；
--   cold_cause 这一行里重算 token 最多的原因（idle / compact / model / other，没有冷启动为空串）。
CREATE TABLE ai_usage_sessions (
  day TEXT NOT NULL,
  source TEXT NOT NULL,
  sid TEXT NOT NULL,
  harness TEXT NOT NULL,
  project TEXT NOT NULL,
  model TEXT NOT NULL,
  requests INTEGER NOT NULL,
  main_n INTEGER NOT NULL,
  main_ctx INTEGER NOT NULL,
  input INTEGER NOT NULL,
  output INTEGER NOT NULL,
  cache_read INTEGER NOT NULL,
  cache_write INTEGER NOT NULL,
  cache_write_1h INTEGER NOT NULL,
  cold_n INTEGER NOT NULL,
  cold_tokens INTEGER NOT NULL,
  cold_cause TEXT NOT NULL,
  PRIMARY KEY (day, source, harness, sid, model)
);

-- ai_usage_prices：模型单价（USD / 百万 token），上传端从 models.dev 解析后随明细带上来，整行覆盖。
CREATE TABLE ai_usage_prices (
  model TEXT PRIMARY KEY,
  p_in REAL NOT NULL,
  p_out REAL NOT NULL,
  p_cw REAL NOT NULL,
  p_cr REAL NOT NULL,
  updated_at INTEGER NOT NULL
);
