## BUG-6978 · 自动按词频重排只给新制的卡记位置，其余没有位置的新卡一直排在最后（误报：复习侧没有自动重排）
- **报告**：2026-12-31（查应用内反馈 iFSCCY8wGL「别的 app 写进来的卡、没有音频的卡几周不出现」时读代码发现，未运行复现）
- **真实性**：❌ 不成立，登记时少看了一处判据。登记时推断「Fushi 复习的牌组也走自动重排，所以只有新制的卡有位置」，但复习从 2026-10-28 的 d923936aa4 起就没有制卡后自动重排，登记日的 develop 与反馈人用的 3.4.2 都是如此：
  - 能力位：`SrsMiningAnkiRepository.supportsAutoReposition` 恒为 false（`fushi/lib/src/srs/srs_mining.dart:1015`；3.4.2 同，`srs_mining.dart:748`），`AutoRepositionAnkiRepository.mineEntry` 见它为 false 就不通知调度器（`fushi/lib/src/anki/auto_reposition_anki_repository.dart:64`）。
  - 链形状：自动重排层包在复习层**里面**（`fushi/lib/src/anki/mining_chain.dart` `miningChainLayers`），复习制卡根本不经过它；去向是复习时设置里也没有这个开关（`fushi/lib/src/settings/settings_schema_card_creation.dart` `_ankiConfiguredRows`）。
  - 所以 `planFreshCardInsertions` 只会用在 AnkiConnect 上，那边每张新卡都有位置，不存在「没落库的位置被当成锚点」。复习里刚制的卡同样没有位置，按添加先后排在其他没有位置的卡后面，不会插到它们前面。
- **「常用词先出」在复习里怎么得到**：牌组「新卡顺序 = 按词频」（默认）出卡时直接读每张卡上的词频名次，旧卡、导入的卡、别的 app 写进来的卡一起排，不写位置、不产生同步记录；选「按位置」的牌组用手动「按词频重排新卡」整组排一次，走的就是只移动必须移动的卡（`packages/fushi_engine/lib/srs/srs_new_card_positions.dart`）。
- **与反馈 iFSCCY8wGL 的关系**：不是它的原因。按代码看，那边最可能是没有词频名次的卡在「按词频」下排最后，新卡有每日上限时一直轮不到（已有「词频 + 等待」新卡顺序）。已排除：没有按音频筛卡的逻辑；经端点写入和换笔记类型都不会暂停卡片（换类型只改类型、字段并接续历史，`native/fushi_fsrs/src/store/gen4/cmd/writes_retype.rs:245`）。
- **[x] ① 不改代码** — 拍板卡 bug6978-new-card-order 选了「复习牌组恢复整组排序」，但前提不成立：照做等于给复习重新加上已经取消的自动重排，「按位置」的牌组会在每次制卡后被改成词频顺序、盖掉用户手动定的位置，并重新产生同步记录（d923936aa4 取消它的原因）。没有症状可修，已回报拍板人重新确认。
- **[x] ② 已有自动化测试** — `fushi/test/srs/srs_mining_test.dart`「模块开着、目标是 Fushi 复习：音频预处理后直接进入 SRS 层、不套自动重排」；`packages/fushi_engine/test/srs/srs_new_card_frequency_order_test.dart`「缺省按词频：有名次的按名次升序先出……不写任何位置」「按词频时位置不压过名次；改成按位置则回到位置序」。
