## BUG-6222 · 复习历史环导致同一条日志被重复投影后误删
- **报告**：2026-12-16，拍板 aC5NqPq09y 选 c。BUG-5558 的旧报告 QW3kL_jEQF / hX_SnLpapZ 与后续 ykCwWkyC1D 的 profile、差异日志逐一吻合。另一组 wJXF70ELn7 / Od6J1RUzfE / bOaSHi1Shg 在两张不可见卡互相继承时，统计归属随带盐 ID 和规范 ID 排序翻转。
- **真实性**：✅ 真 bug。ykCwWkyC1D 的三张不可见卡通过历史链接成环，五条 Anki 日志的落选 ID 全都等于保留 ID。修前的真实重建测试复现五条自我淘汰。
  - 根因在修前的 `native/fushi_fsrs/src/store/caches.rs:1843`。真后代表不含自身，没有可见后代也没有链尾时，环中两张卡会互选为归属卡。分组预插归属卡，随后又把它放入对方的组，导致同一日志进入两个组。跨组去重按日志 ID 删落选副本，赢家也被删掉。
  - 同文件 `:1823` 用原始 ID 排并列候选。协议 3 重建用带盐 ID，新代用规范 ID，先选归属再改写 ID 为时已晚。
- **[x] ① 已修复** — 终端环含自身在内选共同代表，分组只在遍历源卡时加入一次。迁移重建、测试对拍及诊断都在并列时用同一份规范 ID 映射排序，原日志重放与逐行核对照旧。未改持久化格式，不跳过任何差异。
- **[x] ② 已加自动化测试** — `hidden_history_cycle_keeps_each_anki_log_once` 重建五条日志并核查去重探针，`migration_orders_ambiguous_owners_by_canonical_id` 覆盖可见分叉和无可见卡的环，`cyclic_history_with_reversed_owner_order_migrates` 构造带盐和规范顺序相反的两张卡，检查真实迁移提交、统计行数和归属。
- **备注**：未取得用户原库。Windows 报告 aC5NqPq09y / _ymj6Tnjbw / 5dAEmEIfcD 还包含卡片调度列和另两个 profile 的单侧卡行差异，不能据此认定全部解决。旧报告中的 closures 变化只作诊断，不参与判定。
