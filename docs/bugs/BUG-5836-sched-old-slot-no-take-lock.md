## BUG-5836 · 过渡期：代数 ≤30 的调度器发旧版 worker_slot.sh，不认接管者锁 take.lock
- **报告**：2026-12-04（#4872 第三轮复审，集成方登记）
- **真实性**：✅ 真问题（按代码推断，未实测撞到）。代数 31 起，接管一方在 `take.lock` 的 flock 下把锁目录挪成 `lock.aside.<pid>` 判断、再放回（`fushi/tool/dist_test/worker_slot.sh` `try_lock` / `mutex_take`）；新建锁的 `mkdir` 也在同一把锁下。代数 ≤30 的调度器发给 trusted 节点的是它自己那一版 `worker_slot.sh`（`bash -s -- take ...`），新建锁时直接 `mkdir lock`、陈旧接管时 `rm -rf lock && mkdir lock`，不拿 `take.lock`。所以在全部调度器升到 31 之前，trusted 节点上有一个毫秒级窗口：新接管者刚把一把有活 holder 的锁挪开判断，旧接管者的 `mkdir` 恰好落在空位上，旧接管者拿到新锁后跑 `worker_kill.sh` 收「残留」，杀掉原主人的活工作（新接管者看到锁位被占，按不合并规则两份都留着，`put_back`）。shim 节点不受影响：slot.sh 是装在节点上的那份，跟着自动更新一起换。
- **[ ] ① 未修复** — 过渡期问题，不在代数 31 的脚本里打补丁（旧脚本改不到）。所有调度器升到 31 后窗口消失；清理条件：本机与各协作机器上不再有代数 ≤30 的守护进程（`dart tool/sched.dart status` 看代数）。
- **[ ] ② 未加自动化测试** — 窗口在旧脚本里，无法在当前代码上复现。
- **备注**：已写进 `docs/agent/heavy-lease.md`「批间可让出」一条。
