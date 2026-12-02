## BUG-5768 · 带学习进度导入他人 profile 的 fushi-ext 包：重映射日志验不上别名，每批整表重算，导入变成 O(N²)
- **报告**：2026-12-02（BUG-5750 同一个 2.6 GB 包的复测中发现：勾上「导入学习进度」后整包要约 20 小时）
- **真实性**：✅ 真 bug。develop 与 PR #4809 同样慢（逐批对齐，不是回归）。实测（无界面导入、同一台机器）：媒体阶段后
  头几批约 130 条笔记 / 分钟，到 700 条掉到约 65 / 分钟，到 2,500 条只剩 18 / 分钟（每条 3.3 秒）；不勾学习进度时
  整包 24,664 条笔记约 5 分钟。每批 `import_drafts` 回包的 `settled.aliasRebuilds` 为 6～41（别名表整表重算的次数），
  `cacheNotes` / `cacheCards` 等于库里**全部**笔记数（每批把已有笔记的缓存行全重建一遍），所以每批开销随库大小线性涨。
  把真实批次落盘、在同一时刻的库快照上用 Rust 重放（`import_drafts` 原样输入），耗时与计数逐项复现。
  - 根因：fushi-ext 导入到另一个 profile 时，日志 ID 重映射成 `v5(新卡 ID, fushi-log/<原日志 ID>)`
    （`packages/fushi_engine/lib/srs/apkg/srs_apkg_import.dart:2369` `_remapExtLog`，规则
    `native/fushi_fsrs/src/gen4_ids/rules.rs:151` `remapped_log`）。原日志 ID 不在日志里，别名判定验不了它
    （规则注释原话「原日志 ID 没有存下来，别名判定验不了它」，`gen4_ids/alias.rs:1212` `derived_logs` 只认导入 revlog
    与锚点两条公式），结果是 `Unverified(NoMatch)`。
  - 增量证明的条件 b（`native/fushi_fsrs/src/store/gen4/alias.rs:1269`）要求这一批自己的非随机 ID 都验上，否则退回整表
    重算——这条本身是对的：验不上的非随机日志 ID 在全量证据里可能是某个旧 ID 的兜底 ID，只有整表重算能排除。所以凡含
    重映射日志的收尾**每次**都整表重算（批内每次读前的收尾都算，一批几十次），并牵动缓存层整层重建。
  - 次生：整表重算后这些日志按 `A_UNVERIFIED` 落表，进了增量证明的候选池（`how >= 3`），候选池随导入线性变大，之后
    每次增量证明也越来越贵。
  - 触发面：带学习进度、导入**别的 profile** 导出的 fushi-ext 包（换设备 / 新装后导入自己的导出也是别的 profile）。
    默认导入选项不带学习进度（`srs_import_options.dart:46`），所以默认不触发；「从 Anki 迁移」默认带学习进度，但纯 Anki 包
    没有 fushi-ext，也不触发。
- **[ ] ① 未修复** — 根本解要改日志事件的线格式或别名规则（公共契约），已写拍板台事项 `design-remapped-log-alias`，
  等拍板后按选中的方案一次做完，不先交补丁版。
- **[ ] ② 未加自动化测试** — 计划：Rust 层「导入带重映射日志的多批，每批 `aliasRebuilds == 0`、`cacheNotes` 只含本批笔记，
  末尾 `assert_rebuild_is_identity`」，随修复一起加。
- **备注**：
  - 同一个包的 fushi-ext 里约 98% 的 Anki 复习各有两条日志（同卡、同 revlog id、同时刻、不同日志 ID），是导出方库里本来
    就有的重复；统计缓存按（卡, 时刻）只记一条（快照里 15,641 条日志 → 7,875 行 `stats`），不重复计数，只是多写一倍日志。
    不在本条范围内。
  - 不采用的补丁：给导入整批 `hold_aliases` 只把每批几十次整表重算压成一次，仍是每批 O(库大小)，总体仍 O(N²)。
