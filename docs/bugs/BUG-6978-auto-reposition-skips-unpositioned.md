## BUG-6978 · 自动按词频重排只给新制的卡记位置，其余没有位置的新卡一直排在最后
- **报告**：2026-12-31（查应用内反馈 iFSCCY8wGL「别的 app 写进来的卡、没有音频的卡几周不出现」时读代码发现）
- **真实性**：✅ 代码路径确认，未运行复现；只在 BUG-6275 之后的 develop 上，反馈人用的 3.4.2 没有。BUG-6275 把自动重排改成只写本批新制的卡，已有卡当锚点（`fushi/lib/src/anki/anki_deck_reposition.dart:338` `planFreshCardInsertions`）。Fushi 复习里没排过的卡没有落库位置，`newCardsInDeck` 给它的编号只供比较（`packages/fushi_engine/lib/srs/srs_db_store.dart:114`），这里却当成真实锚点；新制卡落库一个位置后，内核按 `new_position IS NULL` 把没位置的卡全排在它后面（`native/fushi_fsrs/src/store/study.rs:849`）。结果：牌组里没手动重排过的旧新卡，以及经 AnkiConnect 兼容端点写进来的卡（`packages/fushi_engine/lib/srs/ankiconnect/srs_ankiconnect_handler.dart:1127` 从不给位置），即使词频更高也排在每张刚制的卡后面；「按位置」出新卡时会被每日上限一直挡住。
- **与反馈 iFSCCY8wGL 的关系**：3.4.2 每次自动重排写整组，外来卡也有位置，本条不是它的原因。按代码看，那边最可能是没有词频名次的卡在「按词频」下排最后，自动重排（新手引导里默认开）又让「按位置」等于词频顺序，两种顺序下都轮不到。已排除：没有按音频筛卡的逻辑；经端点写入和换笔记类型都不会暂停卡片（换类型只改类型、字段并接续历史，`native/fushi_fsrs/src/store/gen4/cmd/writes_retype.rs:245`）。还差：反馈人的自动重排开关状态，以及那些卡的词频字段有没有数字。
- **[ ] ① 未修复** — 待拍板。「自动只写新制卡」是为 Anki 按卡片修改时间裁决同步冲突而设，Fushi 复习按字段记录修改，不需要这条限制。方案 A：复习牌组的自动重排恢复整组最少移动（BUG-3863 的 `srsMinimalMovePositions`），代价是没排过的牌组第一次要给每张新卡写一条修改记录并同步；方案 B：建卡时（含端点写入、导入）就给位置，存量卡补一次。
- **[ ] ② 未加自动化测试** — 随修复补：没有位置的高频旧卡 + 新制的低频卡，自动重排后旧卡仍先出。
