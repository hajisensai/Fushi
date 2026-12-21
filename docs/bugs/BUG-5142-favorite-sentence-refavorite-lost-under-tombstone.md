## BUG-5142 · 同键收藏句合并只留最早 createdAt：删了重收藏后遇到墓碑会被整条压掉
- **报告**：2026-11-22（PR #4065 / BUG-5081 审查时沿代码路径发现，未见用户报告）
- **真实性**：✅ 已用合成数据复现（修前 13 个回归用例全部失败）。`AggregateMergeService.mergeFavoriteSentences` 同内容键只留 createdAt 更早的那条作身份（`packages/fushi_engine/lib/sync/aggregate_merge_service.dart:248`，BUG-5081 之后颜色另取较新时钟，但 createdAt 仍是旧行的），随后 `_arbitrateFavorites` 拿合并后的 createdAt 和删除墓碑比（`packages/fushi_engine/lib/sync/aggregate_sync_service.dart:910`，`_writeFavoriteSentences` 同律）。时序：设备 A 收藏（t1）→ 删（墓碑 t_d）→ 重收藏（t2 > t_d，本机清掉墓碑）；设备 C 还留着 t1 那行、没收到墓碑；设备 B 收到过墓碑。服务端先并 A 与 C（同键，身份取 t1），再并 B 的墓碑：t1 < t_d → 整条被压掉，`latestCreated` 也只看到 t1，墓碑继续存活。重收藏丢失。修前（BUG-5081 之前）同样如此，不是 #4065 引入的。
- **[x] ① 已修复** — 联机同步按最新一次收藏保留整个版本，收藏时间相同按 id 决胜，只有同一版本才合并改色时钟、来源与字幕。两次收藏先合并、旧墓碑跨轮后到时，新时间仍在。快照与落库共用版本和墓碑仲裁，写回在持写锁事务里重读、替换并清理已败出的墓碑。
- **[x] ② 已加自动化测试** — packages/fushi_engine/test/sync/aggregate_favorite_readd_test.dart 覆盖三端六种排列、两种合并树、JSON 往返、倒序重放、真实内存库多轮折叠、同毫秒仲裁、旧版本改色及并发写回。
- **备注**：不改变备份导入的最早身份策略，不新增库列或 wire 字段。已经丢失且所有设备都没有的记录不能凭空还原。
