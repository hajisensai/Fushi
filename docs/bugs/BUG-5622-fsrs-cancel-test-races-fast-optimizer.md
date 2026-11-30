## BUG-5622 · ffi_fsrs_engine_test 的跨 isolate 取消用例在快机器上红：优化在取消前就跑完
- **报告**：2026-11-29（PR #4648 复审：`packages/fushi_srs` 全量在两台 macOS dist worker 上 3 条红，Windows 上同一 suite 绿）
- **真实性**：✅ 真 bug（测试自身的时序依赖，产品代码的取消路径没有问题）。根因 `packages/fushi_srs/test/ffi_fsrs_engine_test.dart:473-510`（修复前）：「computeParameters is cancellable from another isolate」固定用 6000 张卡起一次优化，每 5 ms 轮询进度，等「总数 > 0」再取消，并断言此刻优化还没结束。原生侧 watcher 每 50 ms 才写一次进度、结束时再写最后一次（`native/fushi_fsrs/src/lib.rs` 的 `spawn_watcher`），而取消标志只在 watcher 的下一个周期和 `compute_parameters` 返回后各读一次（同文件 `ffsrs_fit`）。机器够快时整次优化短于一个 watcher 周期：
  - fsrs7 / fsrs6：测试还没读到「总数 > 0」，后台 isolate 已经返回 → `expect(finished, isFalse, reason: 'optimizer finished before cancel')` 红；
  - rwkv：测试读到的是 watcher 结束时写的那一次进度，这时原生侧已过了返回前的取消检查 → 取消落空，`run` 正常给出参数，`throwsA(isCancelled)` 红。

  macOS worker 上整份文件（含三条 6000 张卡的优化）1 秒内跑完（`self-mac.2` batch：118 tests, FAILED in 1s）。与分支无关，是既有红：在基线 `origin/arch/native-hard-deps`（`297861d4e0`，PR #4648 叠在它上面）的干净 checkout 上经 `heavy.dart` 对照跑同一份文件，Windows worker 31 条全过、macOS worker（`self-mac`）同样红（那一次是 fsrs7 落在「取消落空」、rwkv 落在「先跑完」，哪一条落哪种随时序变）。本分支对该文件只把 `tryCreate(...)!` 换成 `create(...)`，没碰 `native/fushi_fsrs` 的优化 / 取消代码。
- **[x] ① 已修复** — 用例不再假设机器多快：只在读到的进度证明「按已观察到的最快速率也至少还要跑 1 秒」时才取消（速率上界来自 watcher 的写入周期：两次读到不同的已完成数之间原生侧至少过了 50 ms）；这份输入等不到那样的时刻（优化自己跑完了）就把卡数翻两番重来，上限 6000 × 256 张，到上限仍等不到直接红。没取消的那一轮必须正常给出参数（别的失败不会被当成「跑得太快」）。断言没有放宽：中途取消 → `SrsFsrsException.isCancelled`。
- **[x] ② 已加自动化测试** — 就是这三条用例本身（`packages/fushi_srs/test/ffi_fsrs_engine_test.dart`「computeParameters is cancellable from another isolate」fsrs7 / fsrs6 / rwkv）。修复后经 `heavy.dart` 在 macOS 与 Windows worker 上各跑一遍整份文件：2 / 2 suite、62 条全过，退出码 0。
- **备注**：没有改原生侧。「取消落在返回前检查之后」时正常给出结果是对的行为（优化确实跑完了），不是产品缺陷。
