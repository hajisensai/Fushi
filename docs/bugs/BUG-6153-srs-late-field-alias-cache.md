## BUG-6153 · SRS 跨设备字段定义迟到后，已收笔记的排序字段仍为空
- **报告**：2026-12-14。集成 #5167 与 #5173 时复核两设备交错写入。第二台设备的定义晚于笔记字段到达时，排序列仍为空，完整重建为「猫」。
- **真实性**：✅ 真问题。修前 native/fushi_fsrs/src/store/gen4/cache.rs:904–949 把别名移动的字段 ID 当作笔记类型 ID，未找到字段所属类型。字段的规范映射已经变化，类型签名却可以相同，SigChange::Same 跳过旧笔记。alias.rs:1188 的全量差分还把自映射行增删误判为规范 ID 变化。
- [x] ① 871f8f75b0 按变动的字段和模板键找出所属类型，包含本批已移除的定义，只重算受影响的类型。全量差分和增量证明都按实际规范 ID 判断变化。
- [x] ② cache.rs 的 late_salted_field_definition_refreshes_unchanged_type 先复现空串与「猫」不等，修后核对整层重建。alias.rs 的 alias_diff_tracks_canonical_changes_not_self_rows 覆盖自映射插删、别名改归、退回自身和写者变化。cache、alias、weigh 合跑 54 项通过，真库基准未跑。
