-- 拍板台「等待中」（2026-12-11，src/decisions.js decisionStage / blockDecisionPlan；CLI scripts/decisions.mjs block / unblock）。
--
-- 为什么：事项拍完进「待执行」后，代理执行途中常要等别人——追问维护者、等外部作者回复、等另一条子事项先拍。
-- 原来只能 note 留言，事项一直停在待执行：维护者在「待拍」看不到追问，巡检代理每轮都当成该动手的。
-- 现在把「卡在谁身上」记成数据，stage 推导出 wait（等待中），默认的代理动作列表不含它。
--
--   blocked_on    等的是谁：另一条事项的 id（子事项；它结单 / 撤回时同一批里自动解除本条），
--                 或 'external:<谁 / 哪里>'（外部等待，只能 unblock 手动解除）。NULL = 没在等。
--   blocked_at    开始等的时刻（毫秒）。
--   blocked_note  等待说明（等什么、为什么）。
--
-- 只加可空列与部分索引：旧 Worker 不读它们，先迁移后部署不受影响。部分索引给「谁阻塞在这条上」的反查
-- （列表每行一次、子事项结单时解除父项）用，只收真在等的行。
ALTER TABLE decisions ADD COLUMN blocked_on TEXT;
ALTER TABLE decisions ADD COLUMN blocked_at INTEGER;
ALTER TABLE decisions ADD COLUMN blocked_note TEXT;

CREATE INDEX IF NOT EXISTS decisions_blocked_on ON decisions (blocked_on) WHERE blocked_on IS NOT NULL;
