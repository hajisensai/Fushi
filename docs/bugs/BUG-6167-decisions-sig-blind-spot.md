## BUG-6167 · decisions-sig-blind-spot
- **报告**：2026-12-15（D1 读额度排查时由增量缓存的随机测试发现；改前就存在）
- **真实性**：✅ 真 bug。根因 `services/leaderboard/src/decisions.js` `decisionsSig`：签名 = MAX(rowid) / MAX(updated_at) / MAX(note id)。一次只改已有事项、且写入方 now 不大于表里现有最大 updated_at（同毫秒、时钟偏差、晚提交）的写入不改变签名，读取方拿到同签名的旧快照，直到之后另有写入换了签名（增量路径回看 5 分钟才能捞回）或 30 分钟强制全量。
- **[ ] ① 未修复** — 根本解：给 decisions 一个单调递增的变更计数（例如 `decision_changes` 单行计数表由写路径同批 +1，或 AFTER UPDATE trigger 写变更序号列），签名与增量都改用它，去掉 updated_at 回看窗口。动 schema 与所有写路径。
- **[ ] ② 未加自动化测试** — 修复时在 `test/decisions_list_cache.test.js` 加「同毫秒改已有事项、无其它写入 → 下一次读取可见」。
- **备注**：PR（D1 读额度：installStats 单遍 + 拍板台增量缓存）里随机测试已覆盖「有后续写入时能捞回」，本条只剩「无后续写入」这一窗口。
