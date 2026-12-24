## BUG-6473 · 别的设备同步来一条类型不对的笔记类型 / 卡片标志，复习库读不出来或再也写不进去
- **报告**：2026-12-25（PR #5784 合并审查，与 BUG-6458 同一机制）
- **真实性**：✅ 真 bug（测试复现）。同步来的修改落日志时不校验值的类型，而 `native/fushi_fsrs/src/registers.rs` 只有 `deck_view` 改成了容错，其余物化遇到类型不符仍报错：
  - `note_type_view`：一个笔记类型的 `termField` 写成数字，`read note_type_views` 整批失败，所有笔记类型都拿不到；缓存层把这个类型当作不在，它的卡全部隐藏；媒体回收（`gen4/cmd/media_gc.rs`）也整个失败。
  - `card_flags`：更严重。卡片标志是一趟缓存刷新整批算的，一张卡的 `flag` 写成字符串，整次收尾报 `flag: expected int?`，这一批同步和之后凡是碰到这张卡的写入都落不了库。
  - `note_view`：`deck` / `noteType` 类型不对的笔记没有缓存行，从牌组里消失。
- **[x] ① 已修复** — 删掉会报错的强转，寄存器里类型不符的值一律按没写过（与牌组同一条规则）；`note_type_view`、`card_flags` 不再返回错误，一处坏值拖垮整批这件事写不出来。笔记只有身份记录缺 `guid` / `noteTypeId` 才算不成形。谁胜出、冲突判定一律不变，类型正确的输入视图逐字节不变。已经中招的库：`CACHE_RULES` 13 → 14，开库时就地重算没有缓存行的笔记与含坏值类型的笔记（`InPlaceStep::MistypedValues`），不整层重建；没有坏值的库一行不动。
- **[x] ② 已加自动化测试** — `registers.rs` 的 `note_type_values_of_the_wrong_type_read_as_never_written`、`note_and_card_values_of_the_wrong_type_read_as_never_written`；`store/gen4/cache.rs` 的 `mistyped_values_from_a_peer_read_as_unset_and_old_rows_are_refreshed_in_place`（收尾成功、行不变、就地升级 == 整层重建）。换回旧的强转后最后这条报 `flag: expected int?, got "red"`。
- **备注**：冻结向量里旧实现抛类型错误的（卡片血统 16 条、`packages/fushi_srs/test/registers/register_vectors_test.dart` 的实体向量）改按新语义判：与把坏值换成 null 的同一份输入结果相同。新旧版本混用时，旧版本仍会读不出来，升级后恢复；缓存行不进同步摘要，不产生差异。
