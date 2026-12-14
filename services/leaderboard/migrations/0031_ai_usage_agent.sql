-- AI 用量明细加「身份」（2026-12-05，src/ai_usage_detail.js；处理台 /dev/usage 的身份筛选、归因与会话里的子代理）。
-- agent：主会话是 main；Claude Code 子代理是 agent-*.meta.json 的 agentType（scout / worker / reviewer …），
--   workflow 里的代理带 wf: 前缀；读不到类型的子任务是 unknown。
-- 身份要进主键（同一天同一模型下主会话和各类子代理各一行），SQLite 改不了主键，只能建新表搬数据。
-- 旧数据：明细行 main → main、sub → unknown；会话行当时主 / 子混在一行，记成 *（页面标「旧数据」）。
-- 上传端重传某天会整天覆盖，旧数据重传后就有身份了。

CREATE TABLE ai_usage_detail_v2 (
  day TEXT NOT NULL,
  source TEXT NOT NULL,
  harness TEXT NOT NULL,
  model TEXT NOT NULL,
  project TEXT NOT NULL,
  kind TEXT NOT NULL,
  agent TEXT NOT NULL,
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
  PRIMARY KEY (day, source, harness, model, project, agent)
);
INSERT INTO ai_usage_detail_v2 (day, source, harness, model, project, kind, agent, requests, input, output, cache_read,
  cache_write, cache_write_1h, cold_n, cold_idle, cold_compact, cold_model, cold_other, updated_at)
SELECT day, source, harness, model, project, kind, CASE kind WHEN 'main' THEN 'main' ELSE 'unknown' END, requests, input,
  output, cache_read, cache_write, cache_write_1h, cold_n, cold_idle, cold_compact, cold_model, cold_other, updated_at
FROM ai_usage_detail;
DROP TABLE ai_usage_detail;
ALTER TABLE ai_usage_detail_v2 RENAME TO ai_usage_detail;

CREATE TABLE ai_usage_sessions_v2 (
  day TEXT NOT NULL,
  source TEXT NOT NULL,
  sid TEXT NOT NULL,
  harness TEXT NOT NULL,
  project TEXT NOT NULL,
  model TEXT NOT NULL,
  agent TEXT NOT NULL,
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
  PRIMARY KEY (day, source, harness, sid, model, agent)
);
INSERT INTO ai_usage_sessions_v2 (day, source, sid, harness, project, model, agent, requests, main_n, main_ctx, input, output,
  cache_read, cache_write, cache_write_1h, cold_n, cold_tokens, cold_cause)
SELECT day, source, sid, harness, project, model, '*', requests, main_n, main_ctx, input, output,
  cache_read, cache_write, cache_write_1h, cold_n, cold_tokens, cold_cause
FROM ai_usage_sessions;
DROP TABLE ai_usage_sessions;
ALTER TABLE ai_usage_sessions_v2 RENAME TO ai_usage_sessions;
